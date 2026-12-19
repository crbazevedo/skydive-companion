import AppKit
import CompanionCore

final class BoxPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

final class HeaderView: NSView {
    override var mouseDownCanMoveWindow: Bool { true }
}

enum Corner: String, CaseIterable { case topLeft = "Top Left", topRight = "Top Right", bottomLeft = "Bottom Left", bottomRight = "Bottom Right" }

/// One floating, movable, resizable text box with its own speech tracker.
final class BoxController: NSObject, NSWindowDelegate, NSTextViewDelegate, NSTextStorageDelegate, ReplyTrackerDelegate {
    let number: Int
    private(set) var name: String
    let panel: BoxPanel
    let textView: CompanionTextView
    let scrollView: NSScrollView
    let tracker: ReplyTracker
    unowned let app: AppDelegate

    private let header = HeaderView()
    private let dot = NSView()
    private let statusLabel = NSTextField(labelWithString: "Idle")
    private let previewLabel = NSTextField(labelWithString: "")
    private var stopButton: NSButton!
    private var muteButton: NSButton!
    private var pauseButton: NSButton!
    private var clearButton: NSButton!
    private var compactButton: NSButton!
    private var moreButton: NSButton!
    private var voiceButton: NSButton!
    let headerHeight: CGFloat = 32

    private(set) var compact = false
    private var expandedContentHeight: CGFloat = 280
    private var restyleFrom: Int?
    private var uiScheduled = false
    private var idleTimer: Timer?
    private var theme: StyleTheme
    private var lastHighlight: NSRange?
    private(set) var inputPathUsed = ""

    init(number: Int, app: AppDelegate, frame: NSRect?) {
        self.number = number
        self.name = "Box \(number)"
        self.app = app
        theme = StyleTheme(size: CGFloat(Pref.double("fontSize")))
        tracker = ReplyTracker(boxID: number, queue: app.queue)
        tracker.languageMode = LanguageMode(rawValue: Pref.string("languageMode")) ?? .auto

        let rect = frame ?? NSRect(x: 0, y: 0, width: 480, height: 340)
        panel = BoxPanel(contentRect: rect, styleMask: [.titled, .closable, .resizable, .miniaturizable],
                         backing: .buffered, defer: false)
        scrollView = NSScrollView()
        textView = CompanionTextView(frame: NSRect(x: 0, y: 0, width: rect.width, height: rect.height))
        super.init()

        tracker.delegate = self
        applyChunkerSettings()

        panel.title = name
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.isReleasedWhenClosed = false
        panel.backgroundColor = .textBackgroundColor
        panel.contentMinSize = NSSize(width: 360, height: headerHeight)
        panel.delegate = self
        applyWindowPrefs()
        if frame == nil {
            panel.setFrameAutosaveName("SkydiveCompanionBox\(number)")
            if !panel.setFrameUsingName("SkydiveCompanionBox\(number)") { placeDefault() }
        }

        buildHeader()
        buildTextView()

        let content = NSView()
        header.translatesAutoresizingMaskIntoConstraints = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(header)
        content.addSubview(scrollView)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: content.topAnchor),
            header.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: headerHeight),
            scrollView.topAnchor.constraint(equalTo: header.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        panel.contentView = content
        refreshUI()
    }

    // MARK: Setup

    private func placeDefault() {
        guard let v = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame else { return }
        let offset = CGFloat((number - 1) % 6) * 28
        let f = NSRect(x: v.maxX - 500 - offset, y: v.maxY - 360 - offset, width: 480, height: 340)
        panel.setFrame(f, display: false)
    }

    private func makeButton(_ symbol: String, _ fallback: String, _ tip: String, _ action: Selector) -> NSButton {
        let b: NSButton
        if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: tip) {
            b = NSButton(image: img, target: self, action: action)
        } else {
            b = NSButton(title: fallback, target: self, action: action)
        }
        b.isBordered = false
        b.toolTip = tip
        b.setAccessibilityLabel(tip)
        b.contentTintColor = .secondaryLabelColor
        b.translatesAutoresizingMaskIntoConstraints = false
        b.widthAnchor.constraint(equalToConstant: 24).isActive = true
        b.heightAnchor.constraint(equalToConstant: 22).isActive = true
        return b
    }

    private func buildHeader() {
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 4.5
        dot.translatesAutoresizingMaskIntoConstraints = false
        dot.widthAnchor.constraint(equalToConstant: 9).isActive = true
        dot.heightAnchor.constraint(equalToConstant: 9).isActive = true
        statusLabel.font = .systemFont(ofSize: 12, weight: .medium)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        previewLabel.font = .systemFont(ofSize: 13)
        previewLabel.textColor = .labelColor
        previewLabel.lineBreakMode = .byTruncatingTail
        previewLabel.setContentHuggingPriority(.init(1), for: .horizontal)
        previewLabel.setContentCompressionResistancePriority(.init(1), for: .horizontal)

        stopButton = makeButton("stop.fill", "■", "Stop speaking and skip the rest of this reply (⌘.)", #selector(stopAction(_:)))
        muteButton = makeButton("speaker.wave.2.fill", "Mute", "Mute this box (⇧⌘M)", #selector(muteAction(_:)))
        pauseButton = makeButton("pause.fill", "Pause", "Pause / resume speech (⇧⌘P)", #selector(pauseAction(_:)))
        clearButton = makeButton("eraser", "Clear", "Clear this box and stop its speech (⌘K)", #selector(clearAction(_:)))
        compactButton = makeButton("rectangle.compress.vertical", "Compact", "Compact: shrink to a one-line strip (⇧⌘C)", #selector(compactAction(_:)))
        moreButton = makeButton("ellipsis.circle", "…", "Box options", #selector(moreAction(_:)))
        voiceButton = makeVoiceButton()

        let stack = NSStackView(views: [dot, statusLabel, previewLabel, voiceButton, stopButton, muteButton, pauseButton, clearButton, compactButton, moreButton])
        stack.orientation = .horizontal
        stack.spacing = 6
        stack.alignment = .centerY
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 6)
        stack.setCustomSpacing(10, after: previewLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            stack.topAnchor.constraint(equalTo: header.topAnchor),
            stack.bottomAnchor.constraint(equalTo: header.bottomAnchor),
        ])
    }

    /// Voice & language picker: a waveform icon plus the box's language (Auto / EN / PT).
    private func makeVoiceButton() -> NSButton {
        let b = NSButton(title: "Auto", target: self, action: #selector(voiceAction(_:)))
        b.image = NSImage(systemSymbolName: "waveform", accessibilityDescription: "Voice and language")
        b.imagePosition = .imageLeading
        b.imageHugsTitle = true
        b.isBordered = false
        b.font = .systemFont(ofSize: 11, weight: .semibold)
        b.contentTintColor = .secondaryLabelColor
        b.setAccessibilityLabel("Voice and language")
        b.translatesAutoresizingMaskIntoConstraints = false
        b.heightAnchor.constraint(equalToConstant: 22).isActive = true
        b.setContentHuggingPriority(.required, for: .horizontal)
        b.setContentCompressionResistancePriority(.required, for: .horizontal)
        return b
    }

    private func buildTextView() {
        let tv = textView
        TextArea.configure(scrollView, tv)
        tv.textContainerInset = NSSize(width: 14, height: 12)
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
        var color = NSColor.tertiaryLabelColor
        var text = "Idle"
        if tracker.muted {
            color = .systemRed; text = "Muted"
        } else if q.muted {
            color = .systemRed; text = "All boxes muted"
        } else if tracker.stoppedReply {
            color = .systemOrange; text = "Stopped · skipping this reply"
        } else if q.paused && (speaking != nil || queued > 0) {
            color = .systemYellow; text = "Paused"
        } else if let s = speaking {
            color = .systemGreen
            text = "Speaking · \(app.voiceLabel(for: s.item))" + (queued > 0 ? " · \(queued) queued" : "")
        } else if queued > 0 {
            color = .systemBlue; text = "Queued (\(queued))"
        } else if tracker.hasPendingText {
            text = "Typing…"
        } else {
            text = "Idle · " + app.voiceSummary(short: true)
        }
        dot.layer?.backgroundColor = color.cgColor
        statusLabel.stringValue = text
        statusLabel.toolTip = text
        if compact {
            let line = speaking?.item.text ?? lastLine()
            previewLabel.stringValue = line
            previewLabel.toolTip = line
        } else {
            previewLabel.stringValue = ""
        }
        let active = speaking != nil || queued > 0
        if tracker.stoppedReply {
            stopButton.image = NSImage(systemSymbolName: "play.circle", accessibilityDescription: "Resume")
            stopButton.toolTip = "Resume speaking new text in this box"
            stopButton.contentTintColor = .systemOrange
        } else {
            stopButton.image = NSImage(systemSymbolName: "stop.fill", accessibilityDescription: "Stop")
            stopButton.toolTip = "Stop speaking and skip the rest of this reply (⌘.)"
            stopButton.contentTintColor = active ? .systemRed : .secondaryLabelColor
        }
        muteButton.image = NSImage(systemSymbolName: tracker.muted ? "speaker.slash.fill" : "speaker.wave.2.fill", accessibilityDescription: "Mute")
        muteButton.contentTintColor = tracker.muted ? .systemRed : .secondaryLabelColor
        muteButton.toolTip = tracker.muted ? "Unmute this box (⇧⌘M)" : "Mute this box (⇧⌘M)"
        pauseButton.image = NSImage(systemSymbolName: q.paused ? "play.fill" : "pause.fill", accessibilityDescription: "Pause")
        pauseButton.contentTintColor = q.paused ? .systemYellow : .secondaryLabelColor
        compactButton.image = NSImage(systemSymbolName: compact ? "rectangle.expand.vertical" : "rectangle.compress.vertical", accessibilityDescription: "Compact")
        let langTitle: String
        switch tracker.languageMode {
        case .auto: langTitle = "Auto"
        case .english: langTitle = "EN"
        case .portuguese: langTitle = "PT"
        }
        if voiceButton.title != langTitle { voiceButton.title = langTitle }
        voiceButton.toolTip = "Voice & language for this box — \(app.voiceSummary(short: false)) · Language: \(tracker.languageMode.menuTitle)"
        updateHighlight()
    }

    private func lastLine() -> String {
        let lines = textView.string.split(whereSeparator: { $0.isNewline })
        return lines.last.map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
    }

    /// Soft background behind the sentence being spoken (render-only; text is not changed).
    private func updateHighlight() {
        let range = Pref.bool("highlight") ? tracker.speakingSegment?.range : nil
        guard range != lastHighlight else { return }
        lastHighlight = range
        guard let tlm = textView.textLayoutManager, let tcs = textView.textContentStorage else { return }
        tlm.removeRenderingAttribute(.backgroundColor, for: tlm.documentRange)
        guard let r = range, r.length > 0, NSMaxRange(r) <= (textView.string as NSString).length,
              let st = tcs.location(tcs.documentRange.location, offsetBy: r.location),
              let en = tcs.location(st, offsetBy: r.length),
              let tr = NSTextRange(location: st, end: en) else { return }
        tlm.addRenderingAttribute(.backgroundColor, value: NSColor.controlAccentColor.withAlphaComponent(0.16), for: tr)
    }

    // MARK: Actions

    @objc func stopAction(_ sender: Any?) {
        if tracker.stoppedReply { tracker.releaseStop() } else { tracker.stopReply() }
    }

    @objc func muteAction(_ sender: Any?) { tracker.setMuted(!tracker.muted) }
    @objc func pauseAction(_ sender: Any?) { app.togglePause(sender) }
    @objc func clearAction(_ sender: Any?) { clearText() }
    @objc func compactAction(_ sender: Any?) { setCompact(!compact) }
    @objc func flushAction(_ sender: Any?) { tracker.flushNow() }

    func clearText() {
        let full = NSRange(location: 0, length: (textView.string as NSString).length)
        guard full.length > 0 else { return }
        if textView.shouldChangeText(in: full, replacementString: "") {
            textView.textStorage?.replaceCharacters(in: full, with: "")
            textView.didChangeText()
        }
    }

    func setCompact(_ c: Bool) {
        guard c != compact else { return }
        var f = panel.frame
        let contentRect = panel.contentRect(forFrameRect: f)
        if c { expandedContentHeight = contentRect.height }
        compact = c
        scrollView.isHidden = c
        let newContent = NSRect(x: 0, y: 0, width: contentRect.width, height: c ? headerHeight : max(expandedContentHeight, 160))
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
