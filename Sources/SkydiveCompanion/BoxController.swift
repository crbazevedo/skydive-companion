import AppKit
import CompanionCore

final class BoxPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

enum Corner: String, CaseIterable { case topLeft = "Top Left", topRight = "Top Right", bottomLeft = "Bottom Left", bottomRight = "Bottom Right" }

/// One floating, movable, resizable text box with its own speech tracker. A box can also be a
/// note: a muted box that keeps an earlier reply in the background ("Keep as Note").
final class BoxController: NSObject, NSWindowDelegate, NSTextViewDelegate, NSTextStorageDelegate, ReplyTrackerDelegate {
    let number: Int
    private(set) var name: String
    let isNote: Bool
    let createdAt = Date()
    let panel: BoxPanel
    let textView: CompanionTextView
    let scrollView: NSScrollView
    let tracker: ReplyTracker
    unowned let app: AppDelegate

    let header = BoxHeader()
    private var highlightView: SpeechHighlightView!
    var headerHeight: CGFloat { Theme.headerHeight }

    private(set) var compact = false
    private var expandedContentHeight: CGFloat = 320
    private var restyleFrom: Int?
    private var uiScheduled = false
    private var idleTimer: Timer?
    private var theme: StyleTheme
    private var lastHighlight: NSRange?
    /// A short message shown in the status capsule for a few seconds.
    private var notice: (text: String, until: Date)?
    private(set) var inputPathUsed = ""

    init(number: Int, app: AppDelegate, frame: NSRect?, isNote: Bool = false, noteText: String? = nil) {
        self.number = number
        self.isNote = isNote
        self.name = isNote ? "Note \(number)" : "Box \(number)"
        self.app = app
        theme = StyleTheme(size: CGFloat(Pref.double("fontSize")))
        tracker = ReplyTracker(boxID: number, queue: app.queue)
        tracker.languageMode = LanguageMode(rawValue: Pref.string("languageMode")) ?? .auto

        let rect = frame ?? NSRect(x: 0, y: 0, width: 480, height: 340)
        panel = BoxPanel(contentRect: rect, styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        scrollView = NSScrollView()
        textView = CompanionTextView(frame: NSRect(x: 0, y: 0, width: rect.width, height: rect.height))
        super.init()

        tracker.delegate = self
        applyChunkerSettings()
        if isNote { tracker.setMuted(true) } // a note is kept to read, never spoken

        panel.title = name
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { panel.standardWindowButton(b)?.isHidden = true }
        panel.isMovableByWindowBackground = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.contentMinSize = NSSize(width: Theme.minContentWidth, height: Theme.headerHeight)
        panel.delegate = self
        applyWindowPrefs()
        if frame == nil && !isNote {
            panel.setFrameAutosaveName("SkydiveCompanionBox\(number)")
            if !panel.setFrameUsingName("SkydiveCompanionBox\(number)") { placeDefault() }
        }

        buildHeader()
        buildTextView()

        let content = Theme.makeBackground()
        let hairline = NSBox()
        hairline.boxType = .separator
        for v in [header, hairline, scrollView] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: content.topAnchor),
            header.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: Theme.headerHeight),
            hairline.topAnchor.constraint(equalTo: header.bottomAnchor),
            hairline.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            hairline.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            scrollView.topAnchor.constraint(equalTo: hairline.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        panel.contentView = content

        if let t = noteText, !t.isEmpty {
            textView.textStorage?.replaceCharacters(in: NSRange(location: 0, length: 0), with: t)
            restyleAll()
        }
        refreshUI()
    }

    // MARK: Setup

    private func placeDefault() {
        guard let v = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame else { return }
        let offset = CGFloat((number - 1) % 6) * 28
        let f = NSRect(x: v.maxX - 500 - offset, y: v.maxY - 360 - offset, width: 480, height: 340)
        panel.setFrame(f, display: false)
    }

    private func buildHeader() {
        let h = header
        h.closeButton.target = self; h.closeButton.action = #selector(closeAction(_:))
        h.voiceButton.target = self; h.voiceButton.action = #selector(voiceAction(_:))
        h.pauseButton.target = self; h.pauseButton.action = #selector(pauseAction(_:))
        h.stopButton.target = self; h.stopButton.action = #selector(stopAction(_:))
        h.muteButton.target = self; h.muteButton.action = #selector(muteAction(_:))
        h.newReplyButton.target = self; h.newReplyButton.action = #selector(newReplyAction(_:))
        h.noteButton.target = self; h.noteButton.action = #selector(keepAsNoteAction(_:))
        h.moreButton.target = self; h.moreButton.action = #selector(moreAction(_:))
        h.onDoubleClick = { [weak self] in self?.compactAction(nil) }
        h.setNoteMode(isNote)
    }

    private func buildTextView() {
        let tv = textView
        TextArea.configure(scrollView, tv)
        tv.textContainerInset = Theme.textInset
        tv.drawsBackground = false
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.usesFindBar = true
        tv.isIncrementalSearchingEnabled = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.isGrammarCheckingEnabled = false
        tv.isAutomaticLinkDetectionEnabled = false
        tv.isAutomaticDataDetectionEnabled = false
        tv.smartInsertDeleteEnabled = false
        tv.isAutomaticTextCompletionEnabled = false
        tv.inlinePredictionType = .no
        if #available(macOS 15.0, *) { tv.writingToolsBehavior = .none }
        tv.font = theme.base
        tv.typingAttributes = theme.baseAttributes
        tv.delegate = self
        tv.textStorage?.delegate = self
        tv.setAccessibilityLabel("\(name) reply text")
        tv.onWillInsert = { [weak self] in self?.startNewReplyIfTypingResumed() ?? false }
        highlightView = TextArea.installHighlight(in: tv)
        highlightView.color = Theme.highlight
    }

    func applyChunkerSettings() {
        tracker.config = Pref.chunkerConfig()
        tracker.replyGap = Pref.double("replyGap")
        tracker.defaultLanguage = Pref.string("defaultLanguage") == "pt" ? .portuguese : .english
    }

    func applyWindowPrefs() {
        let onTop = Pref.bool("keepOnTop")
        panel.isFloatingPanel = onTop
        panel.level = onTop ? .floating : .normal
        var cb: NSWindow.CollectionBehavior = [.fullScreenAuxiliary]
        cb.insert(Pref.bool("allSpaces") ? .canJoinAllSpaces : .managed)
        panel.collectionBehavior = cb
        panel.alphaValue = CGFloat(Pref.double("opacity"))
    }

    func show(activate: Bool) {
        if activate {
            panel.makeKeyAndOrderFront(nil)
        } else {
            panel.orderFrontRegardless()
        }
        panel.makeFirstResponder(textView)
    }

    // MARK: Text changes

    func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
                     range editedRange: NSRange, changeInLength delta: Int) {
        guard editedMask.contains(.editedCharacters) else { return }
        tracker.markedLocation = textView.hasMarkedText() ? textView.markedRange().location : nil
        tracker.textChanged(to: NSString(string: textStorage.string), editedRange: editedRange, changeInLength: delta)
        restyleFrom = min(restyleFrom ?? editedRange.location, editedRange.location)
        lastHighlight = nil
        scheduleUI()
        ensureIdleTimer()
    }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) { return true } // Esc: no-op
        return false
    }

    /// Periodic check while text is pending, so typing pauses can flush speech.
    private func ensureIdleTimer() {
        guard idleTimer == nil else { return }
        let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            self.tracker.idleTick()
            let limit = self.tracker.config.idleFinal + 0.5
            if !self.tracker.hasPendingText || self.tracker.secondsSinceEdit > limit {
                timer.invalidate()
                self.idleTimer = nil
            }
        }
        RunLoop.main.add(t, forMode: .common)
        idleTimer = t
    }

    func trackerDidChange(_ tracker: ReplyTracker) { scheduleUI() }

    private func scheduleUI() {
        guard !uiScheduled else { return }
        uiScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.uiScheduled = false
            if let from = self.restyleFrom, let ts = self.textView.textStorage {
                self.restyleFrom = nil
                MarkdownStyler.restyle(ts, from: from, theme: self.theme)
                self.textView.typingAttributes = self.theme.baseAttributes
            }
            // An emptied box starts again at the top-left, so a new reply is never cut off.
            if self.textView.string.isEmpty { TextArea.scrollToTop(self.scrollView) }
            self.refreshUI()
        }
    }

    func restyleAll() {
        theme = StyleTheme(size: CGFloat(Pref.double("fontSize")))
        textView.font = theme.base
        if let ts = textView.textStorage { MarkdownStyler.restyle(ts, from: 0, theme: theme) }
        textView.typingAttributes = theme.baseAttributes
        lastHighlight = nil
        refreshUI()
    }

    // MARK: Status UI

    func refreshUI() {
        let q: SpeechQueue = app.queue
        let speaking = tracker.speakingSegment
        let queued = tracker.queuedCount
        var color = Theme.Status.idle
        var text: String
        if let n = notice, n.until > Date() {
            color = Theme.Status.stopped; text = n.text
        } else if isNote {
            color = Theme.Status.note
            text = "Note · " + DateFormatter.localizedString(from: createdAt, dateStyle: .none, timeStyle: .short)
        } else if tracker.muted {
            color = Theme.Status.muted; text = "Muted"
        } else if q.muted {
            color = Theme.Status.muted; text = "All boxes muted"
        } else if tracker.stoppedReply {
            color = Theme.Status.stopped; text = "Stopped · skipping this reply"
        } else if q.paused && (speaking != nil || queued > 0) {
            color = Theme.Status.paused; text = "Paused"
        } else if let s = speaking {
            color = Theme.Status.speaking
            text = "Speaking · \(app.voiceLabel(for: s.item))" + (queued > 0 ? " · \(queued) queued" : "")
        } else if queued > 0 {
            color = Theme.Status.queued; text = "Queued (\(queued))"
        } else if tracker.hasPendingText {
            color = Theme.Status.typing; text = "Typing…"
        } else {
            if app.kokoroPhase == .loading { color = Theme.Status.loading }
            text = app.voiceSummary(short: true)
        }
        if !isNote && app.boxes.filter({ !$0.isNote }).count > 1 { text = "\(name) · " + text }
        header.pill.set(text, color: color)

        if compact {
            let line = speaking?.item.text ?? lastLine()
            header.previewLabel.stringValue = line
            header.previewLabel.toolTip = line
        }
        let h = header
        let active = speaking != nil || queued > 0
        if tracker.stoppedReply {
            h.stopButton.setSymbol("play.circle", label: "Resume speaking new text in this box (⌘.)")
            h.stopButton.contentTintColor = .systemOrange
        } else {
            h.stopButton.setSymbol("stop.fill", label: "Stop speaking and skip the rest of this reply (⌘.)")
            h.stopButton.contentTintColor = active ? .systemRed : .secondaryLabelColor
        }
        h.muteButton.setSymbol(tracker.muted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                               label: tracker.muted ? "Unmute this box (⇧⌘M)" : "Mute this box (⇧⌘M)")
        h.muteButton.contentTintColor = tracker.muted ? .systemRed : .secondaryLabelColor
        h.pauseButton.setSymbol(q.paused ? "play.fill" : "pause.fill", label: q.paused ? "Resume speech (⇧⌘P)" : "Pause speech (⇧⌘P)")
        h.pauseButton.contentTintColor = q.paused ? .systemYellow : .secondaryLabelColor
        let langTitle: String
        switch tracker.languageMode {
        case .auto: langTitle = "Auto"
        case .english: langTitle = "EN"
        case .portuguese: langTitle = "PT"
        }
        h.setVoiceTitle(langTitle)
        h.voiceButton.toolTip = "Voice and language for this box — \(app.voiceSummary(short: false)) · Language: \(tracker.languageMode.menuTitle)"
        h.voiceButton.contentTintColor = app.kokoroPhase == .loading ? Theme.Status.loading : .secondaryLabelColor
        updateHighlight()
    }

    private func lastLine() -> String {
        let lines = textView.string.split(whereSeparator: { $0.isNewline })
        return lines.last.map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
    }

    /// Soft background behind the sentence being spoken (a view under the text; see TextArea).
    private func updateHighlight() {
        let range = Pref.bool("highlight") ? tracker.speakingSegment?.range : nil
        guard range != lastHighlight else { return }
        lastHighlight = range
        highlightView.setRange(range)
        app.log.log("highlight", ["box": number, "loc": range?.location ?? -1, "len": range?.length ?? 0,
                                  "item": tracker.speakingSegment?.item.id ?? -1, "rects": highlightView.rects.count])
    }

    /// Shows `text` in the status capsule for `seconds`.
    func flashStatus(_ text: String, seconds: Double = 4) {
        notice = (text, Date().addingTimeInterval(seconds))
        refreshUI()
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds + 0.05) { [weak self] in self?.refreshUI() }
    }

    /// Where the highlight is drawn now (self-test).
    var highlightRects: [NSRect] { highlightView.rects }

    // MARK: Actions

    @objc func stopAction(_ sender: Any?) {
        if tracker.stoppedReply { tracker.releaseStop() } else { tracker.stopReply() }
    }

    @objc func muteAction(_ sender: Any?) {
        guard !isNote else { return }
        tracker.setMuted(!tracker.muted)
    }
    @objc func pauseAction(_ sender: Any?) { app.togglePause(sender) }
    @objc func clearAction(_ sender: Any?) { startNewReply(reason: "button") }
    @objc func newReplyAction(_ sender: Any?) { startNewReply(reason: "button") }
    @objc func keepAsNoteAction(_ sender: Any?) { keepAsNote() }
    @objc func compactAction(_ sender: Any?) { setCompact(!compact) }
    @objc func flushAction(_ sender: Any?) { tracker.flushNow() }
    @objc func closeAction(_ sender: Any?) { panel.performClose(sender) }

    /// Empties the box (stopping its speech) without keeping the text. Used by tests;
    /// people use New Reply, which keeps the text in Earlier Replies.
    func clearText() {
        let full = NSRange(location: 0, length: (textView.string as NSString).length)
        guard full.length > 0 else { return }
        if textView.shouldChangeText(in: full, replacementString: "") {
            textView.textStorage?.replaceCharacters(in: full, with: "")
            textView.didChangeText()
        }
    }

    /// New reply: keep the current text in Earlier Replies, then empty the box and stop its
    /// speech. Nothing to select; nothing is lost.
    func startNewReply(reason: String) {
        let text = textView.string
        guard !text.isEmpty else { return }
        let kept = app.archive(text)
        app.log.log("new-reply", ["box": number, "reason": reason, "kept": kept, "chars": (text as NSString).length])
        clearText()
        panel.makeFirstResponder(textView)
    }

    /// Opt-in: typing that resumes at the end of the box after a quiet period starts a new reply.
    private func startNewReplyIfTypingResumed() -> Bool {
        guard !isNote else { return false }
        let len = (textView.string as NSString).length
        let sel = textView.selectedRange()
        guard sel.length == 0, NewReplyPolicy.startsNewReply(threshold: Pref.double("autoNewReplyAfter"),
                                                             secondsSinceEdit: tracker.secondsSinceEdit, textLength: len,
                                                             insertionAt: sel.location, composing: textView.hasMarkedText()) else { return false }
        startNewReply(reason: "typing-resumed")
        return true
    }

    /// Keep the top edge fixed when a compact panel supplies the note's position.
    var noteFrame: NSRect {
        let height = compact ? expandedContentHeight : panel.contentRect(forFrameRect: panel.frame).height
        return Theme.noteFrame(anchor: panel.frame, contentHeight: height)
    }

    /// Keep as note: the text moves to a muted note box placed behind this one, and this box
    /// starts fresh with the keyboard focus still here.
    func keepAsNote() {
        let text = textView.string
        guard !isNote, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { NSSound.beep(); return }
        app.archive(text)
        app.newNote(text: text, behind: self)
        app.log.log("keep-as-note", ["box": number, "chars": (text as NSString).length])
        clearText()
        panel.makeFirstResponder(textView)
    }

    func setCompact(_ c: Bool) {
        guard c != compact else { return }
        var f = panel.frame
        let contentRect = panel.contentRect(forFrameRect: f)
        if c { expandedContentHeight = contentRect.height }
        compact = c
        scrollView.isHidden = c
        header.showCompactPreview(c)
        let newContent = NSRect(x: 0, y: 0, width: contentRect.width, height: c ? Theme.headerHeight : max(expandedContentHeight, 160))
        let newFrame = panel.frameRect(forContentRect: newContent)
        f.origin.y += f.height - newFrame.height // keep the top edge in place
        f.size.height = newFrame.height
        panel.setFrame(f, display: true, animate: !app.testMode)
        refreshUI()
    }

    func move(to corner: Corner) {
        guard let v = (panel.screen ?? NSScreen.main)?.visibleFrame else { return }
        var f = panel.frame
        let m: CGFloat = 12
        switch corner {
        case .topLeft: f.origin = NSPoint(x: v.minX + m, y: v.maxY - f.height - m)
        case .topRight: f.origin = NSPoint(x: v.maxX - f.width - m, y: v.maxY - f.height - m)
        case .bottomLeft: f.origin = NSPoint(x: v.minX + m, y: v.minY + m)
        case .bottomRight: f.origin = NSPoint(x: v.maxX - f.width - m, y: v.minY + m)
        }
        panel.setFrame(f, display: true, animate: !app.testMode)
    }

    @objc func renameAction(_ sender: Any?) {
        let a = NSAlert()
        a.messageText = "Rename box"
        let field = NSTextField(string: name)
        field.frame = NSRect(x: 0, y: 0, width: 220, height: 24)
        a.accessoryView = field
        a.addButton(withTitle: "Rename")
        a.addButton(withTitle: "Cancel")
        if a.runModal() == .alertFirstButtonReturn, !field.stringValue.isEmpty {
            name = field.stringValue
            panel.title = name
            refreshUI()
        }
    }

    @objc func voiceAction(_ sender: NSButton) {
        let menu = app.makeVoiceMenu(for: self)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    func setLanguageMode(_ mode: LanguageMode) {
        tracker.languageMode = mode
        refreshUI()
    }

    @objc func moreAction(_ sender: NSButton) {
        let menu = app.makeBoxMenu(for: self)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    // MARK: Window

    func windowDidBecomeKey(_ notification: Notification) { app.lastActiveBox = self }

    /// Double-clicking the top edge makes the box compact instead of zooming it.
    func windowShouldZoom(_ window: NSWindow, toFrame newFrame: NSRect) -> Bool {
        compactAction(nil)
        return false
    }

    func windowWillClose(_ notification: Notification) {
        idleTimer?.invalidate()
        idleTimer = nil
        tracker.reset(reason: "box-closed")
        app.boxClosed(self)
    }

    // MARK: Synthetic keyboard input (self-test only)

    /// Delivers a real NSEvent keyDown to the window, exactly like a keystroke from the
    /// keyboard (or from Skydive's typing) once the window server has routed it here.
    @discardableResult
    func sendKey(chars: String, keyCode: UInt16, flags: NSEvent.ModifierFlags = []) -> Bool {
        guard let ev = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                        timestamp: ProcessInfo.processInfo.systemUptime,
                                        windowNumber: panel.windowNumber, context: nil,
                                        characters: chars, charactersIgnoringModifiers: chars,
                                        isARepeat: false, keyCode: keyCode) else { return false }
        if panel.firstResponder !== textView { panel.makeFirstResponder(textView) }
        let before = textView.string
        panel.sendEvent(ev)
        if textView.string != before { if inputPathUsed.isEmpty { inputPathUsed = "NSWindow.sendEvent(keyDown)" }; return true }
        textView.keyDown(with: ev)
        if textView.string != before { if inputPathUsed.isEmpty { inputPathUsed = "NSTextView.keyDown" }; return true }
        return false
    }

    func type(_ ch: Character) {
        if ch == "\n" { sendKey(chars: "\r", keyCode: 36); return }
        let s = String(ch)
        if !sendKey(chars: s, keyCode: 0) {
            textView.insertText(s, replacementRange: textView.selectedRange())
            if inputPathUsed.isEmpty { inputPathUsed = "insertText (fallback)" }
        }
    }

    func backspace() { sendKey(chars: "\u{7F}", keyCode: 51) }
}
