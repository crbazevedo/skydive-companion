import AppKit
import AVFoundation
import Carbon.HIToolbox
import CompanionCore

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation, NSMenuDelegate {
    let options = LaunchOptions(arguments: CommandLine.arguments)
    let log = EventLog.shared
    private(set) var queue: SpeechQueue!
    let native = NativeSpeechEngine()
    let legacy = LegacySpeechEngine()
    private(set) var kokoro: KokoroEngine?
    private(set) var boxes: [BoxController] = []
    private var boxCounter = 0
    weak var lastActiveBox: BoxController?
    private var statusItem: NSStatusItem?
    private var selfTest: SelfTest?
    private var refreshScheduled = false
    private(set) var hotKeyStatus: [String] = []
    /// Earlier replies (all boxes, newest first). In memory only; never written to disk.
    private(set) var history = ReplyHistory()
    /// The app that was in front before a box took the keyboard (for "Return to Previous App").
    let focus = FocusReturn()
    var previousApp: NSRunningApplication? { focus.previous }
    /// The build this process was launched from (to notice when a newer build replaced it).
    let build = BuildInfo()
    private var pendingSample: (lang: SpeechLanguage, boxID: Int)?

    enum KokoroPhase { case off, loading, ready, failed }
    var kokoroPhase: KokoroPhase {
        guard let k = kokoro else { return .off }
        switch k.state {
        case .off: return .off
        case .starting: return .loading
        case .ready: return .ready
        case .failed: return .failed
        }
    }
    var testMode: Bool { options.selftest != nil }

    // MARK: Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        Pref.register()
        if CommandLine.arguments.contains("--list-voices") {
            let all = AVSpeechSynthesisVoice.speechVoices()
            print("speechVoices() returned \(all.count) voices")
            for lang in SpeechLanguage.allCases {
                print("\(lang.displayName) candidates (best first):")
                for v in VoiceCatalog.candidates(lang) { print("  \(VoiceCatalog.label(v))  [\(v.identifier)]") }
                print("  → chosen: \(VoiceCatalog.voice(for: lang).map(VoiceCatalog.label) ?? "none")")
            }
            for id in ["com.apple.siri.natural.Nora", "com.apple.ttsbundle.gryphon-neural_Nora_en-US_premium"] {
                print("by identifier \(id): \(AVSpeechSynthesisVoice(identifier: id).map(VoiceCatalog.label) ?? "not available to this app")")
            }
            exit(0)
        }
        if let p = options.logPath { log.open(path: p) }
        log.keepInMemory = testMode
        log.log("build", ["built": BuildInfo.describe(build.launchedDate)])
        setUpSpeechQueue()
        VoiceCatalog.startObserving { [weak self] in self?.rebuildMenus(); self?.scheduleRefresh() }
        trackPreviousApp()
        applySpeechSettings()
        buildMainMenu()
        buildStatusItem()
        if !options.noHotkeys && !testMode { registerHotKeys() }
        let engine = options.engine ?? Pref.string("engine")
        if engine == "kokoro" { enableKokoro() }
        log.log("launch", [
            "engine": engine,
            "voice_en": VoiceCatalog.voice(for: .english).map(VoiceCatalog.label) ?? "none",
            "voice_pt": VoiceCatalog.voice(for: .portuguese).map(VoiceCatalog.label) ?? "none",
            "hotkeys": hotKeyStatus.joined(separator: "; "),
        ])
        if let scenarios = options.selftest {
            selfTest = SelfTest(app: self, scenarios: scenarios)
            selfTest?.start()
        } else {
            newBox(nil)
            NSApp.activate()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if boxes.isEmpty { newBox(nil) } else { showAllBoxes(nil) }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        queue?.cancelAll(reason: "quit")
        kokoro?.shutdown()
    }

    // MARK: Speech settings

    /// The shared speech queue (no audio until something is spoken).
    func setUpSpeechQueue() {
        queue = SpeechQueue(engines: [native, legacy], log: log)
        queue.onChange = { [weak self] in self?.scheduleRefresh() }
    }

    func applySpeechSettings() {
        let mult = Pref.double("rate")
        let vol = options.volume ?? Float(Pref.double("volume"))
        native.rate = AVSpeechUtteranceDefaultSpeechRate * Float(mult)
        native.volume = vol
        legacy.rateMultiplier = Float(mult)
        legacy.volume = vol
        kokoro?.speed = mult
        kokoro?.volume = vol
        kokoro?.maxWait = Pref.double("kokoroMaxWait")
        for b in boxes { b.applyChunkerSettings() }
    }

    func enableKokoro() {
        guard kokoro == nil else { return }
        let k = KokoroEngine(pythonPath: Pref.string("kokoroPython"), voice: Pref.string("kokoroVoice"), log: log)
        k.onStateChange = { [weak self] in self?.scheduleRefresh(); self?.kokoroStateChanged() }
        kokoro = k
        applySpeechSettings()
        queue.engines = [k, native, legacy]
        k.start()
    }

    func disableKokoro() {
        guard kokoro != nil else { return }
        // Whatever Kokoro is playing is cut off; queued text moves to the macOS voice.
        queue.cancel(reason: "engine-changed") { $0.engineName == "Kokoro" }
        kokoro?.shutdown()
        kokoro = nil
        queue.engines = [native, legacy]
    }

    /// The voice speaking `item`, and why it isn't Kokoro when Kokoro was chosen.
    func voiceLabel(for item: SpeechItem) -> String {
        switch item.engineName {
        case "Kokoro": return "Kokoro \(kokoro?.voice ?? "")"
        case "macOS":
            let name = VoiceCatalog.voice(for: item.language)?.name ?? "macOS"
            guard item.language == .english else { return name }
            switch kokoroPhase {
            case .loading: return "\(name) · Kokoro loading"
            case .failed: return "\(name) · Kokoro unavailable"
            case .ready: return "\(name) · Kokoro from the next reply"
            case .off: return name
            }
        default: return item.engineName
        }
    }

    private func kokoroStateChanged() {
        log.log("kokoro-phase", ["phase": "\(kokoroPhase)"])
        guard let p = pendingSample, kokoroPhase != .loading else { return }
        pendingSample = nil
        enqueueSample(p.lang, boxID: p.boxID)
    }

    // MARK: Earlier replies and notes

    @discardableResult
    func archive(_ text: String) -> Bool { history.archive(text) }

    /// A muted note box with `text`, placed a little below-left of `box` and behind it.
    @discardableResult
    func newNote(text: String, behind box: BoxController) -> BoxController {
        boxCounter += 1
        let step = CGFloat(boxes.filter { $0.isNote }.count % 5 + 1) * 24
        var f = box.panel.frame
        f.origin.x -= step
        f.origin.y -= step
        let note = BoxController(number: boxCounter, app: self, frame: f, isNote: true, noteText: text)
        boxes.append(note)
        note.panel.order(.below, relativeTo: box.panel.windowNumber)
        scheduleRefresh()
        return note
    }

    @objc func openEarlierReply(_ sender: NSMenuItem) {
        guard let text = sender.representedObject as? String else { return }
        let anchor = currentBox.flatMap { $0.isNote ? nil : $0 } ?? boxes.first { !$0.isNote } ?? newBox(nil)
        newNote(text: text, behind: anchor).panel.orderFrontRegardless()
    }

    @objc func forgetEarlierReplies(_ sender: Any?) { history = ReplyHistory() }

    @objc func closeAllNotes(_ sender: Any?) {
        for n in boxes where n.isNote { n.panel.performClose(sender) }
    }

    @objc func newReplyCurrentBox(_ sender: Any?) { currentBox?.startNewReply(reason: "menu") }
    @objc func keepAsNoteCurrentBox(_ sender: Any?) { currentBox?.keepAsNote() }

    @objc func selectAutoNewReply(_ sender: NSMenuItem) {
        guard let v = sender.representedObject as? Double else { return }
        Pref.d.set(v, forKey: "autoNewReplyAfter")
        log.log("auto-new-reply", ["after_s": v])
    }

    // MARK: Focus

    private func trackPreviousApp() {
        if let f = NSWorkspace.shared.frontmostApplication { focus.noteActivation(of: f) }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                          object: nil, queue: .main) { [weak self] n in
            guard let a = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self?.focus.noteActivation(of: a)
        }
    }

    /// Speak whatever is still pending in the current box, then give the keyboard back to the
    /// app that was in front before (⌥⌘↩, also ⌥⌘ with the keypad Enter key). Explicit on
    /// purpose: returning automatically after a pause could send the rest of a reply's typing
    /// into the other app. Half a second later it checks that the companion really let go, and
    /// says so in the box if not.
    @objc func returnToPreviousApp(_ sender: Any?) {
        let box = currentBox
        box?.tracker.flushNow()
        let target = previousApp?.localizedName ?? "none"
        let outcome = focus.returnFocus()
        log.log("return-focus", ["to": target, "outcome": outcome.rawValue])
        guard outcome == .requested else {
            NSSound.beep()
            box?.flashStatus(outcome == .noPreviousApp ? "No previous app to return to" : "Couldn't return to \(target)")
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self else { return }
            let front = NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"
            self.log.log("return-focus-check", ["still_active": NSApp.isActive, "frontmost": front])
            if NSApp.isActive { box?.flashStatus("Still here: macOS didn't switch to \(target)") }
        }
    }

    // MARK: Diagnostics

    /// Opt-in event log for real use: timings and states, with reply text replaced by its length.
    /// Session only; written to ~/Library/Logs/SkydiveCompanion/.
    @objc func toggleDiagnostics(_ sender: Any?) {
        if log.isWriting && options.logPath == nil {
            log.log("diagnostics-stop")
            log.close()
            log.redactsText = false
            return
        }
        guard options.logPath == nil else { return } // the self-test already writes a full log
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/SkydiveCompanion")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        let url = dir.appendingPathComponent("diagnostics-\(f.string(from: Date())).jsonl")
        log.redactsText = true
        log.open(path: url.path)
        diagnosticsPath = url.path
        log.log("diagnostics-start", ["built": BuildInfo.describe(build.launchedDate),
                                      "boxes": boxes.count, "engine": Pref.string("engine")])
    }

    private(set) var diagnosticsPath: String?

    /// Shown in the app and menu-bar menus: which build is running, and a warning when a newer
    /// build has replaced it on disk (quit and reopen to use it).
    private func buildInfoItem() -> NSMenuItem {
        let i = NSMenuItem(title: "", action: #selector(showBuildInfo(_:)), keyEquivalent: "")
        i.target = self
        return i
    }

    @objc func showBuildInfo(_ sender: Any?) {
        let a = NSAlert()
        if let newer = build.newerBuildOnDisk {
            a.messageText = "A newer build is on disk"
            a.informativeText = "This copy was built \(BuildInfo.describe(build.launchedDate)). The build on disk is from \(BuildInfo.describe(newer)). Quit Skydive Companion (⌘Q) and open it again to use the new build."
        } else {
            a.messageText = "Skydive Companion"
            a.informativeText = "Running the build from \(BuildInfo.describe(build.launchedDate))."
        }
        a.runModal()
    }

    // MARK: Boxes

    var currentBox: BoxController? {
        boxes.first(where: { $0.panel.isKeyWindow }) ?? lastActiveBox ?? boxes.last
    }

    @discardableResult
    @objc func newBox(_ sender: Any?) -> BoxController {
        boxCounter += 1
        let frame = testMode ? testFrame(index: boxes.count) : nil
        let box = BoxController(number: boxCounter, app: self, frame: frame)
        boxes.append(box)
        lastActiveBox = box
        box.show(activate: !testMode)
        scheduleRefresh()
        return box
    }

    private func testFrame(index: Int) -> NSRect {
        let v = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        return NSRect(x: v.maxX - 440, y: v.maxY - 250 - CGFloat(index) * 260, width: 420, height: 240)
    }

    func boxClosed(_ box: BoxController) {
        boxes.removeAll { $0 === box }
        if lastActiveBox === box { lastActiveBox = boxes.last }
        scheduleRefresh()
    }

    @objc func showAllBoxes(_ sender: Any?) {
        if boxes.isEmpty { newBox(nil); return }
        for b in boxes { b.panel.orderFrontRegardless() }
    }

    @objc func hideAllBoxes(_ sender: Any?) { for b in boxes { b.panel.orderOut(nil) } }

    @objc func toggleBoxesVisible(_ sender: Any?) {
        if boxes.contains(where: { $0.panel.isVisible }) { hideAllBoxes(sender) } else { showAllBoxes(sender) }
    }

    // MARK: Speech controls

    @objc func stopCurrentBox(_ sender: Any?) { currentBox?.stopAction(sender) }
    @objc func flushCurrentBox(_ sender: Any?) { currentBox?.flushAction(sender) }
    @objc func clearCurrentBox(_ sender: Any?) { currentBox?.startNewReply(reason: "menu") }
    @objc func toggleMuteBox(_ sender: Any?) { currentBox?.muteAction(sender) }
    @objc func toggleCompact(_ sender: Any?) { currentBox?.compactAction(sender) }

    @objc func stopAll(_ sender: Any?) {
        for b in boxes { b.tracker.stopReply() }
        queue.cancelAll(reason: "stop-all")
    }

    @objc func toggleMuteAll(_ sender: Any?) { queue.setMuted(!queue.muted) }

    @objc func togglePause(_ sender: Any?) {
        if queue.paused { queue.resume() } else { queue.pause() }
    }

    func scheduleRefresh() {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.refreshScheduled = false
            for b in self.boxes { b.refreshUI() }
            self.updateStatusIcon()
        }
    }

    // MARK: Menu actions

    // MARK: Voice choices

    /// Which voice each language uses now, e.g. "EN Kokoro af_heart · PT Faber", including
    /// whether Kokoro is still loading or unavailable (and which voice stands in).
    func voiceSummary(short: Bool) -> String {
        let fallback = VoiceCatalog.voice(for: .english)?.name ?? "system default"
        let pt = VoiceCatalog.voice(for: .portuguese)?.name ?? "system default"
        let en: String
        switch kokoroPhase {
        case .off: en = short ? fallback : "\(fallback) (macOS)"
        case .loading: en = "Kokoro loading… \(fallback) until ready"
        case .ready: en = "Kokoro \(kokoro?.voice ?? "")" + (short ? "" : " (macOS fallback \(fallback))")
        case .failed: en = "\(fallback) (Kokoro unavailable)"
        }
        return short ? "EN \(en) · PT \(pt)" : "English: \(en) · Português: \(pt) (macOS)"
    }

    private func confirmKokoro() -> Bool {
        let a = NSAlert()
        a.messageText = "Use Kokoro for English speech?"
        a.informativeText = """
        Kokoro runs on this Mac from ~/Documents/Skydive/kokoro-tts-test with the \
        already-cached model and voice. Nothing is downloaded.

        • It takes several seconds to start; until then, and always for Portuguese, the macOS voice is used.
        • Each new sentence needs ~0.2–0.8 s of synthesis before it is heard (the next one is prepared while the current one plays).
        • Because that folder is inside Documents, macOS may ask once to let Skydive Companion access the Documents folder. If you decline, the macOS voice is used.
        """
        a.addButton(withTitle: "Use Kokoro")
        a.addButton(withTitle: "Cancel")
        return a.runModal() == .alertFirstButtonReturn
    }

    @objc func selectKokoroVoice(_ sender: NSMenuItem) {
        guard let v = sender.representedObject as? String else { return }
        if let k = kokoro, k.voice == v { return }
        if kokoro == nil, !confirmKokoro() { return }
        Pref.d.set(v, forKey: "kokoroVoice")
        Pref.d.set("kokoro", forKey: "engine")
        disableKokoro()
        enableKokoro()
        log.log("voice-selected", ["engine": "Kokoro", "voice": v])
        scheduleRefresh()
    }

    @objc func selectVoice(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        let lang: SpeechLanguage = sender.tag == 1 ? .portuguese : .english
        VoiceCatalog.setVoice(id, for: lang)
        if lang == .english, kokoro != nil {
            // Picking a macOS English voice means: speak English with it (Kokoro off).
            disableKokoro()
            Pref.d.set("native", forKey: "engine")
        }
        log.log("voice-selected", ["engine": "macOS", "lang": lang.rawValue, "id": id])
        scheduleRefresh()
    }

    /// Speaks a short fixed sample with the voice now chosen for that language. While Kokoro is
    /// loading, the English sample waits for it (instead of playing another voice).
    @objc func hearSample(_ sender: NSMenuItem) {
        guard !queue.muted, let choice = sender.representedObject as? BoxChoice else { NSSound.beep(); return }
        let lang: SpeechLanguage = choice.value == "pt" ? .portuguese : .english
        let boxID = (choice.box ?? currentBox)?.number ?? 0
        if lang == .english && kokoroPhase == .loading {
            pendingSample = (lang, boxID)
            log.log("sample-waits-for-kokoro", [:])
            return
        }
        enqueueSample(lang, boxID: boxID)
    }

    private func enqueueSample(_ lang: SpeechLanguage, boxID: Int) {
        let text = lang == .english
            ? "Hello. This is the English voice for Skydive replies."
            : "Olá. Esta é a voz em português para as respostas do Skydive."
        queue.cancel(reason: "sample-replaced") { $0.owner == nil }
        queue.enqueue(SpeechItem(id: queue.makeID(), boxID: boxID, text: text, language: lang, owner: nil))
    }

    @objc func selectSpeed(_ sender: NSMenuItem) {
        guard let v = sender.representedObject as? Double else { return }
        Pref.d.set(v, forKey: "rate")
        applySpeechSettings()
    }

    @objc func selectLanguage(_ sender: NSMenuItem) {
        guard let choice = sender.representedObject as? BoxChoice, let mode = LanguageMode(rawValue: choice.value),
              let box = choice.box ?? currentBox else { return }
        box.setLanguageMode(mode)
        Pref.d.set(mode.rawValue, forKey: "languageMode") // new boxes start with the latest choice
        log.log("language-selected", ["mode": mode.rawValue, "box": box.number])
    }

    @objc func togglePref(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        Pref.d.set(!Pref.bool(key), forKey: key)
        applySpeechSettings()
        for b in boxes { b.applyWindowPrefs(); b.refreshUI() }
    }

    @objc func selectOpacity(_ sender: NSMenuItem) {
        guard let v = sender.representedObject as? Double else { return }
        Pref.d.set(v, forKey: "opacity")
        for b in boxes { b.applyWindowPrefs() }
    }

    @objc func moveBox(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let c = Corner(rawValue: raw) else { return }
        currentBox?.move(to: c)
    }

    @objc func biggerText(_ sender: Any?) { changeFont(by: 1) }
    @objc func smallerText(_ sender: Any?) { changeFont(by: -1) }
    @objc func defaultText(_ sender: Any?) { Pref.d.removeObject(forKey: "fontSize"); for b in boxes { b.restyleAll() } }
    private func changeFont(by d: Double) {
        Pref.d.set(min(40, max(10, Pref.double("fontSize") + d)), forKey: "fontSize")
        for b in boxes { b.restyleAll() }
    }

    @objc func renameBox(_ sender: Any?) { currentBox?.renameAction(sender) }
    @objc func closeBox(_ sender: Any?) { currentBox?.panel.performClose(sender) }
    @objc func showAbout(_ sender: Any?) { NSApp.orderFrontStandardAboutPanel(sender); NSApp.activate() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(selectKokoroVoice(_:)):
            let v = item.representedObject as? String ?? ""
            let on = kokoro?.voice == v
            item.state = on ? .on : .off
            item.title = "Kokoro · \(v) — neural, local" + (on ? " (\(kokoro?.statusText ?? ""))" : "…")
        case #selector(selectVoice(_:)):
            let lang: SpeechLanguage = item.tag == 1 ? .portuguese : .english
            let picked = VoiceCatalog.voice(for: lang)?.identifier == item.representedObject as? String
            // With Kokoro on, the picked macOS English voice is only the fallback: shown as "–".
            item.state = !picked ? .off : (lang == .english && kokoro != nil ? .mixed : .on)
        case #selector(hearSample(_:)):
            if (item.representedObject as? BoxChoice)?.value == "en" {
                item.title = kokoroPhase == .loading ? "Hear English Sample (plays when Kokoro is ready)" : "Hear English Sample"
            }
            return !queue.muted
        case #selector(selectAutoNewReply(_:)):
            item.state = abs(Pref.double("autoNewReplyAfter") - (item.representedObject as? Double ?? -1)) < 0.001 ? .on : .off
        case #selector(newReplyCurrentBox(_:)), #selector(keepAsNoteCurrentBox(_:)):
            return currentBox.map { !$0.isNote } ?? false
        case #selector(closeAllNotes(_:)):
            return boxes.contains { $0.isNote }
        case #selector(returnToPreviousApp(_:)):
            item.title = "Finish Reply and Return to " + (previousApp?.localizedName ?? "Previous App")
        case #selector(toggleDiagnostics(_:)):
            item.state = log.isWriting && options.logPath == nil ? .on : .off
            item.title = item.state == .on
                ? "Record Diagnostic Log (no reply text) — \(URL(fileURLWithPath: diagnosticsPath ?? "").lastPathComponent)"
                : "Record Diagnostic Log (no reply text)"
            return options.logPath == nil
        case #selector(showBuildInfo(_:)):
            if let newer = build.newerBuildOnDisk {
                item.title = "⚠︎ Older build running — newer build from \(BuildInfo.describe(newer)): quit and reopen"
            } else {
                item.title = "Build: \(BuildInfo.describe(build.launchedDate))"
            }
        case #selector(selectSpeed(_:)):
            item.state = abs(Pref.double("rate") - (item.representedObject as? Double ?? 0)) < 0.001 ? .on : .off
        case #selector(selectLanguage(_:)):
            let choice = item.representedObject as? BoxChoice
            let box = choice?.box ?? currentBox
            item.state = box?.tracker.languageMode.rawValue == choice?.value ? .on : .off
            return box != nil
        case #selector(togglePref(_:)):
            item.state = Pref.bool(item.representedObject as? String ?? "") ? .on : .off
        case #selector(selectOpacity(_:)):
            item.state = abs(Pref.double("opacity") - (item.representedObject as? Double ?? 0)) < 0.001 ? .on : .off
        case #selector(toggleMuteAll(_:)):
            item.state = queue.muted ? .on : .off
        case #selector(toggleMuteBox(_:)):
            item.state = currentBox?.tracker.muted == true ? .on : .off
            return currentBox != nil
        case #selector(togglePause(_:)):
            item.title = queue.paused ? "Resume Speech" : "Pause Speech"
        case #selector(stopCurrentBox(_:)):
            item.title = currentBox?.tracker.stoppedReply == true ? "Resume Speaking in This Box" : "Stop Speaking (skip rest of reply)"
            return currentBox != nil
        case #selector(toggleCompact(_:)):
            item.state = currentBox?.compact == true ? .on : .off
            return currentBox != nil
        case #selector(flushCurrentBox(_:)), #selector(clearCurrentBox(_:)), #selector(moveBox(_:)),
             #selector(renameBox(_:)), #selector(closeBox(_:)):
            return currentBox != nil
        default:
            break
        }
        return true
    }

    // MARK: Menus

    private func item(_ title: String, _ action: Selector, _ key: String = "", _ mods: NSEvent.ModifierFlags = [.command],
                      rep: Any? = nil, tag: Int = 0, target: AnyObject? = nil) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.keyEquivalentModifierMask = mods
        i.target = target ?? self
        i.representedObject = rep
        i.tag = tag
        return i
    }

    private func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let m = NSMenu(title: title)
        items.forEach(m.addItem)
        i.submenu = m
        return i
    }

    private func speechItems(includeShortcuts: Bool, box: BoxController?) -> [NSMenuItem] {
        let k = includeShortcuts
        var items: [NSMenuItem] = [
            item("Speak Pending Text Now", #selector(flushCurrentBox(_:)), k ? "\r" : ""),
            item("Stop Speaking (skip rest of reply)", #selector(stopCurrentBox(_:)), k ? "." : ""),
            item("Stop All Boxes", #selector(stopAll(_:)), k ? "." : "", [.command, .option]),
            item("Mute This Box", #selector(toggleMuteBox(_:)), k ? "m" : "", [.command, .shift]),
            item("Mute All Boxes", #selector(toggleMuteAll(_:)), k ? "m" : "", [.command, .shift, .option]),
            item("Pause Speech", #selector(togglePause(_:)), k ? "p" : "", [.command, .shift]),
            item("Finish Reply and Return to Previous App", #selector(returnToPreviousApp(_:)), k ? "\r" : "", [.command, .option]),
        ]
        if k {
            // Same commands on the keypad Enter key (fn-Return on laptops), hidden from the menu.
            items.append(hiddenShortcut(#selector(flushCurrentBox(_:)), enterKey, [.command]))
            items.append(hiddenShortcut(#selector(returnToPreviousApp(_:)), enterKey, [.command, .option]))
        }
        items += [
            item("Record Diagnostic Log (no reply text)", #selector(toggleDiagnostics(_:))),
            .separator(),
        ]
        if box == nil {
            items += voiceItems(box: nil)
        } else {
            items.append(submenu("Voice & Language", voiceItems(box: box)))
        }
        items.append(.separator())
        items.append(item("Start Early at Commas", #selector(togglePref(_:)), rep: "fastStart"))
        items.append(item("Speak Partial Phrases During Typing Pauses", #selector(togglePref(_:)), rep: "speakDuringPauses"))
        items.append(item("Highlight Sentence Being Spoken", #selector(togglePref(_:)), rep: "highlight"))
        return items
    }

    /// The keypad Enter key (fn-Return on laptop keyboards).
    private var enterKey: String { String(UnicodeScalar(UInt8(NSEnterCharacter))) }

    /// A shortcut that works but isn't listed in the menu.
    private func hiddenShortcut(_ action: Selector, _ key: String, _ mods: NSEvent.ModifierFlags) -> NSMenuItem {
        let i = item("", action, key, mods)
        i.isHidden = true
        i.allowsKeyEquivalentWhenHidden = true
        return i
    }

    private func info(_ title: String) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        i.isEnabled = false
        return i
    }

    /// Language, voice model and voice choices. One list, used by the box's waveform button,
    /// its ⋯ menu, the Speech menu and the menu-bar icon. `box` nil means the current box.
    private func voiceItems(box: BoxController?) -> [NSMenuItem] {
        var items: [NSMenuItem] = [.sectionHeader(title: box.map { "Language of \($0.name)" } ?? "Language of this box")]
        for mode in LanguageMode.allCases {
            items.append(item(mode.menuTitle, #selector(selectLanguage(_:)), rep: BoxChoice(mode.rawValue, box)))
        }

        items.append(.sectionHeader(title: "English voice"))
        let kokoroVoices = KokoroVoices.cached()
        for v in kokoroVoices {
            let i = item("Kokoro · \(v) — neural, local…", #selector(selectKokoroVoice(_:)), rep: v)
            i.toolTip = "Kokoro-82M model already on this Mac (~/Documents/Skydive/kokoro-tts-test). More natural; English only; a few seconds to start."
            items.append(i)
        }
        if kokoroVoices.isEmpty { items.append(info("Kokoro: no cached voice found (nothing is downloaded)")) }
        items += voiceList(.english, tag: 0)
        items.append(item("Hear English Sample", #selector(hearSample(_:)), rep: BoxChoice("en", box)))

        items.append(.sectionHeader(title: "Voz em português"))
        items += voiceList(.portuguese, tag: 1)
        items.append(info("Kokoro has no Portuguese voice on this Mac"))
        items.append(item("Ouvir amostra em português", #selector(hearSample(_:)), rep: BoxChoice("pt", box)))

        items.append(.separator())
        let speeds: [(Double, String)] = [(0.9, "Slower"), (1.0, "Normal"), (1.15, "Faster"), (1.3, "Fastest")]
        items.append(submenu("Speed", speeds.map { s in item(s.1, #selector(selectSpeed(_:)), rep: s.0) }))
        return items
    }

    /// The best few macOS voices (and the chosen one) inline, the rest in a submenu.
    private func voiceList(_ lang: SpeechLanguage, tag: Int) -> [NSMenuItem] {
        let all = VoiceCatalog.candidates(lang)
        guard !all.isEmpty else { return [info("No macOS voice installed for this language")] }
        let chosen = VoiceCatalog.voice(for: lang)?.identifier
        var inline = Array(all.prefix(5))
        if let c = all.first(where: { $0.identifier == chosen }), !inline.contains(c) { inline.append(c) }
        let rest = all.filter { !inline.contains($0) }
        let make: (AVSpeechSynthesisVoice) -> NSMenuItem = { v in
            self.item("macOS · " + VoiceCatalog.label(v), #selector(self.selectVoice(_:)), rep: v.identifier, tag: tag)
        }
        var items = inline.map(make)
        if !rest.isEmpty {
            items.append(submenu(lang == .english ? "More macOS English Voices" : "Mais vozes macOS em português", rest.map(make)))
        }
        return items
    }

    func makeVoiceMenu(for box: BoxController) -> NSMenu {
        lastActiveBox = box
        let m = NSMenu()
        voiceItems(box: box).forEach(m.addItem)
        return m
    }

    private func layoutItems(includeShortcuts: Bool) -> [NSMenuItem] {
        let k = includeShortcuts
        let opacities: [Double] = [1.0, 0.85, 0.7, 0.5]
        let opacityItems: [NSMenuItem] = opacities.map { v in
            item("\(Int(v * 100))%", #selector(selectOpacity(_:)), rep: v)
        }
        let cornerItems: [NSMenuItem] = Corner.allCases.map { c in
            item(c.rawValue, #selector(moveBox(_:)), rep: c.rawValue)
        }
        return [
            item("Compact Box", #selector(toggleCompact(_:)), k ? "c" : "", [.command, .shift]),
            item("Keep Boxes on Top", #selector(togglePref(_:)), rep: "keepOnTop"),
            item("Show Boxes on All Spaces", #selector(togglePref(_:)), rep: "allSpaces"),
            submenu("Opacity", opacityItems),
            submenu("Move Box To", cornerItems),
        ]
    }

    /// Reply handling: new reply, keep as note, earlier replies, automatic new reply.
    private func replyItems(includeShortcuts: Bool) -> [NSMenuItem] {
        let k = includeShortcuts
        let autos: [(Double, String)] = [(0, "Off"), (5, "5 seconds"), (10, "10 seconds"), (30, "30 seconds"), (60, "1 minute")]
        let newReply = item("New Reply (keeps this text in Earlier Replies)", #selector(newReplyCurrentBox(_:)), k ? "k" : "")
        let note = item("Keep as Note (moves this text to a note behind the box)", #selector(keepAsNoteCurrentBox(_:)), k ? "k" : "", [.command, .shift])
        return [
            newReply,
            note,
            earlierRepliesItem(),
            submenu("Start New Reply When Typing Resumes After", autos.map { a in item(a.1, #selector(selectAutoNewReply(_:)), rep: a.0) }),
            item("Close All Notes", #selector(closeAllNotes(_:))),
        ]
    }

    private func earlierRepliesItem() -> NSMenuItem {
        let i = NSMenuItem(title: "Earlier Replies", action: nil, keyEquivalent: "")
        let m = EarlierRepliesMenu(title: "Earlier Replies")
        m.delegate = self
        i.submenu = m
        return i
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu is EarlierRepliesMenu else { return }
        menu.removeAllItems()
        if history.entries.isEmpty { menu.addItem(info("No earlier replies yet")); return }
        menu.addItem(info("Choose one to open it as a note"))
        for e in history.entries {
            let time = DateFormatter.localizedString(from: e.date, dateStyle: .none, timeStyle: .short)
            menu.addItem(item("\(time) — \(ReplyHistory.title(e.text))", #selector(openEarlierReply(_:)), rep: e.text))
        }
        menu.addItem(.separator())
        menu.addItem(item("Forget Earlier Replies", #selector(forgetEarlierReplies(_:))))
    }

    func makeBoxMenu(for box: BoxController) -> NSMenu {
        lastActiveBox = box
        let m = NSMenu()
        if !box.isNote {
            replyItems(includeShortcuts: false).forEach(m.addItem)
            m.addItem(item("Finish Reply and Return to Previous App", #selector(returnToPreviousApp(_:))))
            m.addItem(.separator())
        }
        m.addItem(item("Rename…", #selector(renameBox(_:))))
        m.addItem(item("New Box", #selector(newBox(_:))))
        m.addItem(.separator())
        for i in layoutItems(includeShortcuts: false) { m.addItem(i) }
        m.addItem(item("Bigger Text", #selector(biggerText(_:))))
        m.addItem(item("Smaller Text", #selector(smallerText(_:))))
        if !box.isNote {
            m.addItem(.separator())
            for i in speechItems(includeShortcuts: false, box: box) { m.addItem(i) }
        }
        m.addItem(.separator())
        m.addItem(item(box.isNote ? "Close Note" : "Close Box", #selector(closeBox(_:))))
        return m
    }

    func buildMainMenu() {
        let main = NSMenu()

        let appMenu = NSMenu()
        appMenu.addItem(item("About Skydive Companion", #selector(showAbout(_:))))
        appMenu.addItem(buildInfoItem())
        appMenu.addItem(.separator())
        appMenu.addItem(NSMenuItem(title: "Hide Skydive Companion", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h"))
        let hideOthers = NSMenuItem(title: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(hideOthers)
        appMenu.addItem(.separator())
        appMenu.addItem(NSMenuItem(title: "Quit Skydive Companion", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        let appItem = NSMenuItem(); appItem.submenu = appMenu; main.addItem(appItem)

        let file = NSMenu(title: "File")
        file.addItem(item("New Box", #selector(newBox(_:)), "n"))
        file.addItem(item("Rename Box…", #selector(renameBox(_:))))
        file.addItem(item("Close Box", #selector(closeBox(_:)), "w"))
        let fileItem = NSMenuItem(title: "File", action: nil, keyEquivalent: ""); fileItem.submenu = file; main.addItem(fileItem)

        let edit = NSMenu(title: "Edit")
        edit.addItem(NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z"))
        let redo = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(redo)
        edit.addItem(.separator())
        edit.addItem(NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        edit.addItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        edit.addItem(NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        edit.addItem(NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        edit.addItem(.separator())
        let find = NSMenuItem(title: "Find…", action: #selector(NSTextView.performFindPanelAction(_:)), keyEquivalent: "f")
        find.tag = Int(NSFindPanelAction.showFindPanel.rawValue)
        edit.addItem(find)
        replyItems(includeShortcuts: true).forEach(edit.addItem)
        let editItem = NSMenuItem(title: "Edit", action: nil, keyEquivalent: ""); editItem.submenu = edit; main.addItem(editItem)

        let speech = NSMenu(title: "Speech")
        speechItems(includeShortcuts: true, box: nil).forEach(speech.addItem)
        let speechItem = NSMenuItem(title: "Speech", action: nil, keyEquivalent: ""); speechItem.submenu = speech; main.addItem(speechItem)

        let view = NSMenu(title: "View")
        view.addItem(item("Bigger Text", #selector(biggerText(_:)), "="))
        view.addItem(item("Smaller Text", #selector(smallerText(_:)), "-"))
        view.addItem(item("Default Text Size", #selector(defaultText(_:)), "0"))
        view.addItem(.separator())
        layoutItems(includeShortcuts: true).forEach(view.addItem)
        view.addItem(.separator())
        view.addItem(item("Show All Boxes", #selector(showAllBoxes(_:))))
        view.addItem(item("Hide All Boxes", #selector(hideAllBoxes(_:))))
        let viewItem = NSMenuItem(title: "View", action: nil, keyEquivalent: ""); viewItem.submenu = view; main.addItem(viewItem)

        let window = NSMenu(title: "Window")
        window.addItem(NSMenuItem(title: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"))
        window.addItem(NSMenuItem(title: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: ""))
        let windowItem = NSMenuItem(title: "Window", action: nil, keyEquivalent: ""); windowItem.submenu = window; main.addItem(windowItem)

        NSApp.mainMenu = main
        NSApp.windowsMenu = window
    }

    private func buildStatusItem() {
        let si = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem = si
        si.menu = makeStatusMenu()
        updateStatusIcon()
    }

    private func makeStatusMenu() -> NSMenu {
        let m = NSMenu()
        m.addItem(item("New Box", #selector(newBox(_:))))
        m.addItem(item("Show All Boxes", #selector(showAllBoxes(_:))))
        m.addItem(item("Hide All Boxes  (⌃⌥⌘B toggles)", #selector(hideAllBoxes(_:))))
        m.addItem(.separator())
        m.addItem(item("Stop All Speech  (⌃⌥⌘.)", #selector(stopAll(_:))))
        m.addItem(item("Mute All Boxes  (⌃⌥⌘M)", #selector(toggleMuteAll(_:))))
        m.addItem(item("Pause Speech  (⌃⌥⌘P)", #selector(togglePause(_:))))
        m.addItem(.separator())
        m.addItem(submenu("Voice & Language", voiceItems(box: nil)))
        m.addItem(earlierRepliesItem())
        m.addItem(item("Close All Notes", #selector(closeAllNotes(_:))))
        m.addItem(.separator())
        m.addItem(buildInfoItem())
        m.addItem(NSMenuItem(title: "Quit Skydive Companion", action: #selector(NSApplication.terminate(_:)), keyEquivalent: ""))
        return m
    }

    /// Voice lists are built into the menus; rebuild them when macOS's voices change.
    private func rebuildMenus() {
        buildMainMenu()
        statusItem?.menu = makeStatusMenu()
    }

    private func updateStatusIcon() {
        guard let button = statusItem?.button else { return }
        let symbol: String
        if queue.muted { symbol = "speaker.slash" }
        else if queue.paused { symbol = "pause.circle" }
        else if queue.current != nil { symbol = "text.bubble.fill" }
        else { symbol = "text.bubble" }
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Skydive Companion")
        button.toolTip = "Skydive Companion"
    }

    // MARK: Global shortcuts (Carbon hot keys: no Accessibility permission needed)

    private func registerHotKeys() {
        let mods = UInt32(controlKey | optionKey | cmdKey)
        let defs: [(String, Int, () -> Void)] = [
            ("⌃⌥⌘. stop all", kVK_ANSI_Period, { [weak self] in self?.stopAll(nil) }),
            ("⌃⌥⌘M mute all", kVK_ANSI_M, { [weak self] in self?.toggleMuteAll(nil) }),
            ("⌃⌥⌘P pause", kVK_ANSI_P, { [weak self] in self?.togglePause(nil) }),
            ("⌃⌥⌘B show/hide boxes", kVK_ANSI_B, { [weak self] in self?.toggleBoxesVisible(nil) }),
        ]
        for (label, code, handler) in defs {
            let ok = HotKeys.register(keyCode: UInt32(code), modifiers: mods, handler: handler)
            hotKeyStatus.append("\(label): \(ok ? "ok" : "unavailable")")
        }
    }
}

/// Minimal Carbon global hot-key registry.
enum HotKeys {
    private static var handlers: [UInt32: () -> Void] = [:]
    private static var refs: [EventHotKeyRef?] = []
    private static var installed = false

    static func register(keyCode: UInt32, modifiers: UInt32, handler: @escaping () -> Void) -> Bool {
        if !installed {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
                var hk = EventHotKeyID()
                GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                  nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
                let id = hk.id
                DispatchQueue.main.async { HotKeys.handlers[id]?() }
                return noErr
            }, 1, &spec, nil, nil)
            guard status == noErr else { return false }
            installed = true
        }
        let id = UInt32(handlers.count + 1)
        var ref: EventHotKeyRef?
        let hkID = EventHotKeyID(signature: OSType(0x534B_4456), id: id) // 'SKDV'
        let status = RegisterEventHotKey(keyCode, modifiers, hkID, GetApplicationEventTarget(), 0, &ref)
        guard status == noErr else { return false }
        handlers[id] = handler
        refs.append(ref)
        return true
    }
}

/// A menu choice that belongs to one box (nil: whichever box is current when chosen).
final class BoxChoice: NSObject {
    let value: String
    weak var box: BoxController?
    init(_ value: String, _ box: BoxController?) {
        self.value = value
        self.box = box
    }
}

/// The Earlier Replies submenu, rebuilt each time it opens.
final class EarlierRepliesMenu: NSMenu {}
