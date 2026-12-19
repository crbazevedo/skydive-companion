import AppKit
import AVFoundation
import CompanionCore

/// In-app end-to-end test. Types controlled sample text into real boxes by sending
/// NSEvent keyDown events to the window (the same path a keystroke from Skydive takes
/// once macOS routes it to the focused box), and checks the speech events.
/// Launch: SkydiveCompanion --selftest all --volume 0.05 --log /path/events.jsonl --report /path/report.json
@MainActor
final class SelfTest {
    unowned let app: AppDelegate
    let log = EventLog.shared
    let scenarios: [String]
    private var results: [[String: Any]] = []
    private var metrics: [String: Any] = [:]
    private var box1: BoxController!
    private var displayMisses = 0
    private var keystrokes = 0

    init(app: AppDelegate, scenarios: [String]) {
        self.app = app
        self.scenarios = scenarios
    }

    func start() {
        Task { @MainActor in await self.runAll() }
    }

    // MARK: Helpers

    private func sleep(_ s: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(max(0, s) * 1_000_000_000))
    }

    /// Types text keystroke by keystroke; returns the time each character was delivered.
    @discardableResult
    private func type(_ b: BoxController, _ text: String, cps: Double = 35) async -> [Double] {
        var times: [Double] = []
        for ch in text {
            b.type(ch)
            times.append(log.now)
            keystrokes += 1
            // The character must be in the text view immediately after the keystroke.
            if ch != "\n", !b.textView.string.contains(ch) { displayMisses += 1 }
            await sleep(1 / cps)
        }
        return times
    }

    private func backspace(_ b: BoxController, _ n: Int, cps: Double = 25) async {
        for _ in 0..<n { b.backspace(); await sleep(1 / cps) }
    }

    @discardableResult
    private func waitFor(_ timeout: Double, _ cond: () -> Bool) async -> Bool {
        let end = log.now + timeout
        while log.now < end {
            if cond() { return true }
            await sleep(0.02)
        }
        return cond()
    }

    @discardableResult
    private func waitIdle(_ timeout: Double = 25) async -> Bool {
        let ok = await waitFor(timeout) {
            self.app.queue.isIdle && self.app.boxes.allSatisfy { !$0.tracker.hasPendingText }
        }
        await sleep(0.2)
        return ok
    }

    private func events(_ kind: String, since m: Int) -> [EventLog.Event] {
        log.since(m).filter { $0.kind == kind }
    }

    private func started(since m: Int) -> [String] {
        events("start", since: m).compactMap { $0.string("text") }
    }

    private func check(_ scenario: String, _ name: String, _ ok: Bool, _ detail: String = "") {
        results.append(["scenario": scenario, "check": name, "pass": ok, "detail": detail])
        log.log("check", ["scenario": scenario, "check": name, "pass": ok, "detail": detail])
        print("\(ok ? "PASS" : "FAIL")  [\(scenario)] \(name)\(detail.isEmpty ? "" : "  — \(detail)")")
        fflush(stdout)
    }

    private func ms(_ s: Double) -> Int { Int((s * 1000).rounded()) }

    private func menuKey(_ chars: String, keyCode: UInt16, flags: NSEvent.ModifierFlags) -> Bool {
        guard let ev = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                        timestamp: ProcessInfo.processInfo.systemUptime,
                                        windowNumber: box1.panel.windowNumber, context: nil,
                                        characters: chars, charactersIgnoringModifiers: chars,
                                        isARepeat: false, keyCode: keyCode) else { return false }
        return NSApp.mainMenu?.performKeyEquivalent(with: ev) ?? false
    }

    private func selectAllAndDelete(_ b: BoxController) {
        b.textView.selectAll(nil)
        b.backspace()
    }

    private func resetAll() async {
        if app.queue.paused { app.queue.resume() }
        if app.queue.muted { app.queue.setMuted(false) }
        for b in app.boxes {
            if b.tracker.muted { b.tracker.setMuted(false) }
            b.clearText()
            b.tracker.releaseStop()
            b.tracker.languageMode = .auto
        }
        app.queue.cancelAll(reason: "test-reset")
        await sleep(0.4)
    }

    // MARK: Run

    @MainActor
    private func runAll() async {
        // Kokoro runs last: it switches English to Kokoro for the rest of the process.
        let all = ["stream", "pause-phrase", "edit-queued", "edit-spoken", "stop", "mute", "clear",
                   "pause", "boxes", "markdown", "portuguese", "layout", "voices", "kokoro"]
        let list = scenarios.contains("all") ? all : scenarios
        box1 = app.newBox(nil)
        await sleep(0.6)
        log.log("selftest-begin", ["scenarios": list.joined(separator: ",")])
        for s in list {
            log.log("scenario", ["name": s])
            print("— \(s)")
            switch s {
            case "kokoro": await kokoroScenario()
            case "stream": await stream(runs: 3, label: "stream")
            case "pause-phrase": await pausePhrase()
            case "edit-queued": await editQueued()
            case "edit-spoken": await editSpoken()
            case "stop": await stopScenario()
            case "mute": await muteScenario()
            case "clear": await clearScenario()
            case "pause": await pauseScenario()
            case "boxes": await boxesScenario()
            case "markdown": await markdownScenario()
            case "portuguese": await portugueseScenario()
            case "layout": await layoutScenario()
            case "voices": await voicesScenario()
            default: print("unknown scenario \(s)")
            }
            await resetAll()
        }
        finish()
    }

    // MARK: Scenarios

    /// The controlled sample from the test plan: finish the first sentence, pause, continue.
    private func stream(runs: Int, label: String) async {
        var lat: [Int] = []
        var latFromSpace: [Int] = []
        var ahead: [Int] = []
        var engines: [String] = []
        for run in 1...runs {
            let m = log.mark
            let t = await type(box1, "Hello, friend. ")
            let tPeriod = t[13]   // "." entered
            let tSpace = t[14]    // boundary complete (space after ".")
            await sleep(1.0)
            let t2s = await type(box1, "This is a live speech test.")
            let t2 = t2s.last!
            await waitIdle()
            let starts = events("start", since: m)
            let expected = ["Hello, friend.", "This is a live speech test."]
            let got = starts.compactMap { $0.string("text") }
            check(label, "run \(run): both sentences spoken once, in order", got == expected, "\(got)")
            if let s1 = starts.first(where: { $0.string("text") == expected[0] }) {
                lat.append(ms(s1.t - tPeriod))
                latFromSpace.append(ms(s1.t - tSpace))
                ahead.append(ms(t2 - s1.t))
                engines.append(s1.string("engine") ?? "?")
                check(label, "run \(run): speech began before the reply was finished (t1 < t2)", s1.t < t2,
                      "t1−t0 = \(ms(s1.t - tPeriod)) ms from '.' (\(ms(s1.t - tSpace)) ms from the space); started \(ms(t2 - s1.t)) ms before the last character")
            } else {
                check(label, "run \(run): first sentence started", false)
            }
            let c2 = events("commit", since: m).first { $0.string("text") == expected[1] }
            if let c2 {
                metrics["\(label)_final_sentence_commit_after_last_key_ms_run\(run)"] = ms(c2.t - t2)
            }
            await resetAll()
        }
        metrics["\(label)_t1_minus_t0_ms_from_period"] = lat
        metrics["\(label)_t1_minus_t0_ms_from_space"] = latFromSpace
        metrics["\(label)_speech_start_before_reply_end_ms"] = ahead
        metrics["\(label)_engine"] = engines
        check(label, "typed characters visible in the box immediately after each keystroke", displayMisses == 0,
              "\(displayMisses) misses in \(keystrokes) keystrokes; input path: \(box1.inputPathUsed)")
    }

    private func pausePhrase() async {
        let m = log.mark
        let text = "Here is a quick summary of the three changes, which I made to the build script and the test runner, so you can review them"
        let t = await type(box1, text, cps: 35)
        let tEnd = t.last!
        await sleep(3.2)
        await type(box1, " later.")
        await waitIdle()
        let commits = events("commit", since: m)
        let reasons = commits.compactMap { $0.string("reason") }
        check("pause-phrase", "long first sentence starts early at a comma", reasons.first == "fast-clause", "\(reasons)")
        if let s1 = events("start", since: m).first {
            check("pause-phrase", "speech started while the sentence was still being typed", s1.t < tEnd,
                  "started \(ms(tEnd - s1.t)) ms before typing paused")
        }
        let joined = started(since: m).joined(separator: " ")
        check("pause-phrase", "every word spoken exactly once, in order (pause flushes partial phrase)",
              joined == text + " later.", "chunks: \(started(since: m))")
    }

    private func editQueued() async {
        let m = log.mark
        let first = "First, this sentence keeps the voice busy for a few seconds while typing continues."
        await type(box1, first + " ", cps: 60)
        await type(box1, "Second has a tpyo. ", cps: 60)
        let firstSpeaking = app.queue.current?.text == first && app.queue.currentStarted
        let queuedBefore = box1.tracker.queuedCount
        await backspace(box1, 6)
        await type(box1, "typo. ", cps: 40)
        await waitIdle()
        let got = started(since: m)
        check("edit-queued", "typo fixed before it was heard: corrected text spoken, typo never",
              got == [first, "Second has a typo."], "\(got)")
        check("edit-queued", "correction happened while the first sentence was audible and the typo was queued",
              firstSpeaking && queuedBefore == 1, "first speaking=\(firstSpeaking) queued=\(queuedBefore)")
        let cancels = events("cancel", since: m).filter { $0.string("reason") == "edited" }
        check("edit-queued", "queued typo chunk was cancelled, not spoken",
              cancels.contains { ($0.string("text") ?? "").contains("tpyo") && $0.string("was") == "queued" })
    }

    private func editSpoken() async {
        let m = log.mark
        await type(box1, "Alpha sentence is spoken first. ")
        await waitIdle()
        let m2 = log.mark
        box1.textView.setSelectedRange(NSRange(location: 0, length: 5))
        await type(box1, "Gamma")
        await sleep(1.6)
        check("edit-spoken", "editing already-spoken text does not re-speak it",
              events("commit", since: m2).isEmpty && events("start", since: m2).isEmpty)
        box1.textView.setSelectedRange(NSRange(location: (box1.textView.string as NSString).length, length: 0))
        await type(box1, "Beta follows. ")
        await waitIdle()
        await type(box1, "The answer is 42. ")
        await waitIdle()
        await backspace(box1, 4)
        await type(box1, "43. ")
        await waitIdle()
        let got = started(since: m)
        check("edit-spoken", "no repeats; a correction to heard text speaks only the replacement",
              got == ["Alpha sentence is spoken first.", "Beta follows.", "The answer is 42.", "43."], "\(got)")
    }

    private func stopScenario() async {
        let m = log.mark
        await type(box1, "One is the first sentence of a longer reply. Two should not be heard after stop. Three also stays silent. ", cps: 80)
        await waitFor(5) { self.app.queue.current?.text.hasPrefix("One") == true && self.app.queue.currentStarted }
        await sleep(0.3)
        let tStop = log.now
        box1.panel.makeFirstResponder(box1.textView)
        app.lastActiveBox = box1
        let viaMenu = menuKey(".", keyCode: 47, flags: .command)
        if !viaMenu { box1.stopAction(nil) }
        let cancel = events("cancel", since: m).first { ($0.string("text") ?? "").hasPrefix("One") }
        check("stop", "⌘. stops the sentence being spoken immediately",
              cancel?.string("was") == "speaking" && (cancel.map { $0.t - tStop } ?? 9) < 0.15,
              "via \(viaMenu ? "menu shortcut ⌘." : "Stop button action"); \(cancel.map { "\(ms($0.t - tStop)) ms" } ?? "no cancel")")
        await type(box1, "Four is still part of the stopped reply. ", cps: 80)
        await sleep(3.5)
        await type(box1, "Five starts a new reply. ")
        await waitIdle()
        let got = started(since: m)
        check("stop", "queued and still-arriving text of the stopped reply stays silent; a new reply after a pause speaks",
              got == ["One is the first sentence of a longer reply.", "Five starts a new reply."], "\(got)")
    }

    private func muteScenario() async {
        let m = log.mark
        box1.muteAction(nil)
        await type(box1, "Muted text must stay silent. ")
        await sleep(1.0)
        box1.muteAction(nil)
        await type(box1, "Unmuted text is spoken. ")
        await waitIdle()
        app.toggleMuteAll(nil)
        await type(box1, "Global mute also silences this. ")
        await sleep(1.0)
        app.toggleMuteAll(nil)
        await type(box1, "Back to normal. ")
        await waitIdle()
        let got = started(since: m)
        check("mute", "box mute and global mute keep text visible but silent; unmute does not replay",
              got == ["Unmuted text is spoken.", "Back to normal."], "\(got)")
    }

    private func clearScenario() async {
        let m = log.mark
        await type(box1, "This sentence will be cleared while it is speaking. And this one was queued. ", cps: 80)
        await waitFor(5) { self.app.queue.currentStarted }
        await sleep(0.4)
        let tClear = log.now
        selectAllAndDelete(box1)
        let cancels = events("cancel", since: m)
        let speakingCancel = cancels.first { $0.string("was") == "speaking" }
        check("clear", "select-all + delete stops speech at once and drops the queue",
              speakingCancel != nil && (speakingCancel.map { $0.t - tClear } ?? 9) < 0.15
                && cancels.contains { $0.string("text") == "And this one was queued." } && box1.textView.string.isEmpty,
              speakingCancel.map { "stopped \(ms($0.t - tClear)) ms after the delete key" } ?? "no cancel")
        await type(box1, "Fresh start after clearing. ")
        await waitIdle()
        let got = started(since: m)
        check("clear", "old text never resumes; only the new text is spoken",
              got == ["This sentence will be cleared while it is speaking.", "Fresh start after clearing."], "\(got)")
    }

    private func pauseScenario() async {
        let m = log.mark
        let first = "Pausing in the middle of this sentence should resume without repeating it."
        await type(box1, first + " Then the next one follows. ", cps: 80)
        await waitFor(5) { self.app.queue.currentStarted }
        await sleep(0.8)
        let tP = log.now
        app.togglePause(nil)
        await sleep(1.5)
        let during = log.since(m).filter { ($0.kind == "start" || $0.kind == "finish") && $0.t > tP }
        app.togglePause(nil)
        await waitIdle()
        let got = started(since: m)
        check("pause", "nothing advances while paused", during.isEmpty, "\(during.map { $0.kind })")
        check("pause", "resume continues the same sentence (no repeat), then the queue continues",
              got == [first, "Then the next one follows."], "\(got)")
        if let s = events("start", since: m).first, let f = events("finish", since: m).first {
            metrics["pause_first_sentence_wall_time_ms"] = ms(f.t - s.t)
        }
    }

    private func boxesScenario() async {
        let box2 = app.newBox(nil)
        await sleep(0.4)
        let m = log.mark
        let a = "Box one speaks first, and this sentence is fairly long so it keeps going."
        await type(box1, a + " ", cps: 80)
        await waitFor(5) { self.app.queue.currentStarted }
        await type(box2, "Box two waits its turn. ", cps: 80)
        await type(box1, "Box one adds a third sentence. ", cps: 80)
        let order = app.queue.pending.map { $0.boxID }
        check("boxes", "one shared queue in commit order across boxes", order == [box2.number, box1.number], "pending boxes: \(order)")
        selectAllAndDelete(box1)
        await waitIdle()
        let starts = events("start", since: m)
        let got = starts.compactMap { $0.string("text") }
        check("boxes", "clearing box 1 cancels only box 1; box 2 still speaks",
              got == [a, "Box two waits its turn."] && starts.last?.int("box") == box2.number, "\(got)")
        let m2 = log.mark
        await type(box2, "Closing this box stops its speech right away. ", cps: 80)
        await waitFor(5) { self.app.queue.currentStarted }
        await sleep(0.3)
        let tClose = log.now
        box2.panel.performClose(nil)
        let c = events("cancel", since: m2).first
        check("boxes", "closing a box stops its speech", c?.string("was") == "speaking" && (c.map { $0.t - tClose } ?? 9) < 0.15,
              c.map { "\(ms($0.t - tClose)) ms" } ?? "no cancel")
        await type(box1, "Box one still works after closing box two. ")
        await waitIdle()
        check("boxes", "remaining box keeps working", started(since: m2).last == "Box one still works after closing box two.")
        check("boxes", "box 2 closed and removed", !app.boxes.contains { $0 === box2 })
    }

    private func markdownScenario() async {
        let m = log.mark
        let text = "## Summary\n- **Build** is fixed.\n- Run `npm test` to check.\n```\nlet x = 1. Not spoken.\n```\nSee [the docs](https://example.com/docs) for details. "
        await type(box1, text, cps: 60)
        await waitIdle()
        let got = started(since: m)
        check("markdown", "markers, code block and URL are not read aloud",
              got == ["Summary.", "Build is fixed.", "Run npm test to check.", "See the docs for details."], "\(got)")
        await sleep(0.2)
        let s = box1.textView.string as NSString
        let ts = box1.textView.textStorage!
        let buildLoc = s.range(of: "Build").location
        let headLoc = s.range(of: "Summary").location
        let codeLoc = s.range(of: "let x").location
        let boldFont = ts.attribute(.font, at: buildLoc, effectiveRange: nil) as? NSFont
        let headFont = ts.attribute(.font, at: headLoc, effectiveRange: nil) as? NSFont
        let codeFont = ts.attribute(.font, at: codeLoc, effectiveRange: nil) as? NSFont
        let isBold = boldFont.map { NSFontManager.shared.traits(of: $0).contains(.boldFontMask) } ?? false
        let isMono = codeFont.map { $0.isFixedPitch || $0.fontName.lowercased().contains("mono") } ?? false
        check("markdown", "live formatting: bold, larger heading, monospaced code (characters unchanged)",
              isBold && (headFont?.pointSize ?? 0) > (boldFont?.pointSize ?? 99) && isMono && s.isEqual(to: text),
              "bold=\(isBold) heading=\(headFont?.pointSize ?? 0)pt code=\(codeFont?.fontName ?? "?")")
    }

    private func portugueseScenario() async {
        let m = log.mark
        await type(box1, "This reply starts in English. ")
        await type(box1, "Olá, amigo. Este é um teste de voz em português. ")
        await waitIdle()
        let speaks = events("speak", since: m)
        let langs = speaks.map { "\($0.string("lang") ?? "?"):\($0.string("engine") ?? "?")" }
        check("portuguese", "auto language routing per chunk (en, pt, pt)",
              speaks.compactMap { $0.string("lang") } == ["en", "pt", "pt"], "\(langs)")
        metrics["voice_en"] = VoiceCatalog.voice(for: .english).map(VoiceCatalog.label) ?? "none"
        metrics["voice_pt"] = VoiceCatalog.voice(for: .portuguese).map(VoiceCatalog.label) ?? "none"
        check("portuguese", "Portuguese chunks use the Faber (Piper) voice when installed",
              VoiceCatalog.voice(for: .portuguese)?.name == "Faber", metrics["voice_pt"] as? String ?? "")
    }

    /// The text area in the real box: wraps at the box width, never scrolls sideways, and
    /// starts again at the top-left after Clear (the bug seen in the first visible run).
    private func layoutScenario() async {
        box1.muteAction(nil) // layout only; nothing needs to be heard
        let tv = box1.textView
        let clip = box1.scrollView.contentView
        func verify(_ label: String) {
            let tlm = tv.textLayoutManager!
            tlm.ensureLayout(for: tlm.documentRange)
            let used = tlm.usageBoundsForTextContainer.maxX
            let wrap = tv.textContainer?.size.width ?? 0
            let ok = abs(tv.frame.width - clip.bounds.width) < 0.5 && clip.bounds.origin.x == 0 && used <= wrap + 0.5
            check("layout", "\(label): text wraps inside the box, no sideways scroll", ok,
                  "box \(Int(clip.bounds.width)) pt, text view \(Int(tv.frame.width)) pt, text uses \(Int(used)) of \(Int(wrap)) pt, x \(Int(clip.bounds.origin.x))")
        }
        let expected = Pref.d.object(forKey: "fontSize") == nil ? 18 : Pref.double("fontSize")
        check("layout", "text size is 18 pt by default (or the user's saved size)", Double(tv.font?.pointSize ?? 0) == expected,
              "\(tv.font?.pointSize ?? 0) pt")
        await type(box1, "This long line is typed without a break and includes https://example.com/a/very/long/path/without/any/spaces/so/it/must/wrap then more words at the end. ", cps: 90)
        await sleep(0.3)
        verify("long line")
        for width in [360.0, 640.0, 420.0] {
            var f = box1.panel.frame
            f.size.width = width
            box1.panel.setFrame(f, display: true)
            await sleep(0.3)
            tv.scrollRangeToVisible(tv.selectedRange())
            verify("resized to \(Int(width)) pt")
        }
        await type(box1, String(repeating: "Another line so the box scrolls down.\n", count: 10), cps: 120)
        await sleep(0.3)
        let scrolledY = clip.bounds.origin.y
        box1.clearAction(nil)
        await sleep(0.3)
        check("layout", "Clear returns to the top-left", clip.bounds.origin == .zero && scrolledY > 0,
              "was scrolled to y \(Int(scrolledY)); now \(clip.bounds.origin)")
        await type(box1, "New reply starts at the first letter. ", cps: 60)
        await sleep(0.3)
        verify("new reply after Clear")
        box1.muteAction(nil)
    }

    /// The voice & language button and menu, as a person would use them.
    private func voicesScenario() async {
        let button = findButton(in: box1.panel.contentView, label: "Voice and language")
        check("voices", "box header has the voice & language button", button != nil, button.map { "title \"\($0.title)\"" } ?? "missing")
        let menu = app.makeVoiceMenu(for: box1)
        let items = allItems(menu)
        let titles = items.map(\.title)
        func find(_ sel: Selector, _ test: (NSMenuItem) -> Bool) -> NSMenuItem? { items.first { $0.action == sel && test($0) } }
        let langPT = find(#selector(AppDelegate.selectLanguage(_:))) { ($0.representedObject as? BoxChoice)?.value == "portuguese" }
        let langAuto = find(#selector(AppDelegate.selectLanguage(_:))) { ($0.representedObject as? BoxChoice)?.value == "auto" }
        let kokoroItems = items.filter { $0.action == #selector(AppDelegate.selectKokoroVoice(_:)) }
        let enVoices = items.filter { $0.action == #selector(AppDelegate.selectVoice(_:)) && $0.tag == 0 }
        let ptVoices = items.filter { $0.action == #selector(AppDelegate.selectVoice(_:)) && $0.tag == 1 }
        check("voices", "menu offers language, voice model (Kokoro) and voices for both languages",
              langPT != nil && langAuto != nil && !kokoroItems.isEmpty && !enVoices.isEmpty && ptVoices.contains { $0.title.contains("Faber") },
              "Kokoro: \(kokoroItems.map(\.title)); English voices: \(enVoices.count); Portuguese: \(ptVoices.map(\.title))")
        metrics["voice_menu_titles"] = titles.filter { !$0.isEmpty }

        // Language: force Português, check the button and the routing, then back to Auto.
        // Only what is really saved (object(forKey:) would also return the registered default).
        let savedLanguagePref = Pref.d.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "local.skydive.companion")?["languageMode"]
        let m = log.mark
        if let i = langPT { NSApp.sendAction(i.action!, to: i.target, from: i) }
        await sleep(0.2)
        let ptTitle = button?.title ?? ""
        await type(box1, "Forced language check. ")
        await waitIdle()
        let lang = events("speak", since: m).first?.string("lang")
        check("voices", "choosing Português only routes this box to Portuguese and the button shows PT",
              box1.tracker.languageMode == .portuguese && ptTitle == "PT" && lang == "pt", "button \(ptTitle), spoken as \(lang ?? "?")")
        if let i = langAuto { NSApp.sendAction(i.action!, to: i.target, from: i) }
        await sleep(0.2)
        check("voices", "back to Auto", box1.tracker.languageMode == .auto && button?.title == "Auto", button?.title ?? "")
        // Leave the user's saved preference exactly as it was.
        if let v = savedLanguagePref { Pref.d.set(v, forKey: "languageMode") } else { Pref.d.removeObject(forKey: "languageMode") }

        // Samples.
        for (value, expectLang) in [("en", "en"), ("pt", "pt")] {
            let m2 = log.mark
            if let i = find(#selector(AppDelegate.hearSample(_:)), { ($0.representedObject as? BoxChoice)?.value == value }) {
                NSApp.sendAction(i.action!, to: i.target, from: i)
            }
            await waitIdle()
            let sp = events("speak", since: m2).first
            let started = !events("start", since: m2).isEmpty
            let voice = VoiceCatalog.voice(for: expectLang == "pt" ? .portuguese : .english)?.name ?? "?"
            check("voices", "\(value == "en" ? "Hear English Sample" : "Ouvir amostra em português") plays",
                  started && sp?.string("lang") == expectLang, "\(sp?.string("engine") ?? "no speech") · \(voice)")
        }

        // Voice 4 (Siri) as seen by the app.
        let all = AVSpeechSynthesisVoice.speechVoices()
        metrics["speech_voices_count"] = all.count
        metrics["voice4_in_speechVoices"] = all.contains { $0.identifier == "com.apple.siri.natural.Nora" }
        metrics["voice4_by_identifier"] = ["com.apple.siri.natural.Nora", "com.apple.ttsbundle.gryphon-neural_Nora_en-US_premium"].map {
            "\($0): " + (AVSpeechSynthesisVoice(identifier: $0).map(VoiceCatalog.label) ?? "not available")
        }
        metrics["voice_en_candidates_top"] = VoiceCatalog.candidates(.english).prefix(6).map(VoiceCatalog.label)
    }

    private func findButton(in view: NSView?, label: String) -> NSButton? {
        guard let view else { return nil }
        if let b = view as? NSButton, b.accessibilityLabel() == label { return b }
        for sub in view.subviews { if let b = findButton(in: sub, label: label) { return b } }
        return nil
    }

    private func allItems(_ menu: NSMenu) -> [NSMenuItem] {
        menu.items.flatMap { [$0] + ($0.submenu.map(allItems) ?? []) }
    }

    private func kokoroScenario() async {
        if app.kokoro == nil { app.enableKokoro() } // no prompt in the test; the user's setting is not changed
        guard let k = app.kokoro else { check("kokoro", "engine enabled", false); return }
        let tWait = log.now
        let ready = await waitFor(60) { k.state == .ready || { if case .failed = k.state { return true }; return false }() }
        check("kokoro", "Kokoro helper ready (offline, cached af_heart)", ready && k.state == .ready,
              "\(k.statusText); load \(k.loadMs ?? -1) ms; waited \(ms(log.now - tWait)) ms")
        guard k.state == .ready else { return }
        await stream(runs: 2, label: "kokoro-stream")
        let audio = log.events.filter { $0.kind == "kokoro-audio" }
        metrics["kokoro_synth_ms"] = audio.compactMap { $0.int("synth_ms") }
        metrics["kokoro_audio_ms"] = audio.compactMap { $0.int("audio_ms") }
        metrics["kokoro_load_ms"] = k.loadMs ?? -1
        let m = log.mark
        await type(box1, "Olá, amigo. Este é um teste de voz em português. ")
        await waitIdle()
        let engines = events("start", since: m).compactMap { $0.string("engine") }
        check("kokoro", "Portuguese text falls back to the macOS (Faber) voice", engines == ["macOS", "macOS"], "\(engines)")
    }

    // MARK: Report

    private func finish() {
        let failed = results.filter { ($0["pass"] as? Bool) != true }.count
        metrics["input_path"] = box1?.inputPathUsed ?? ""
        metrics["engine_kokoro"] = app.kokoro?.statusText ?? "off"
        let report: [String: Any] = ["passed": results.count - failed, "failed": failed, "checks": results, "metrics": metrics]
        if let p = app.options.reportPath,
           let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
            FileManager.default.createFile(atPath: p, contents: data)
        }
        print("\n\(results.count - failed) passed, \(failed) failed")
        if let d = try? JSONSerialization.data(withJSONObject: metrics, options: [.prettyPrinted, .sortedKeys]),
           let s = String(data: d, encoding: .utf8) { print(s) }
        fflush(stdout)
        app.kokoro?.shutdown()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { exit(failed == 0 ? 0 : 1) }
    }
}
