import AppKit

/// Header icon button: 30 × 30 target, 16 pt SF Symbol, hover and pressed backgrounds.
/// It acts on the first click even while another app is in front (Stop must be one click).
final class HeaderButton: NSButton {
    private var hovering = false { didSet { updateBackground() } }
    private var trackingArea: NSTrackingArea?

    convenience init(symbol: String, label: String, title: String = "") {
        self.init(frame: NSRect(x: 0, y: 0, width: Theme.hitTarget, height: Theme.hitTarget))
        isBordered = false
        setButtonType(.momentaryChange)
        self.title = title
        imagePosition = title.isEmpty ? .imageOnly : .imageLeading
        imageHugsTitle = true
        font = .systemFont(ofSize: 12, weight: .semibold)
        contentTintColor = .secondaryLabelColor
        wantsLayer = true
        layer?.cornerRadius = Theme.buttonCorner
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(greaterThanOrEqualToConstant: Theme.hitTarget).isActive = true
        heightAnchor.constraint(equalToConstant: Theme.hitTarget).isActive = true
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        setSymbol(symbol, label: label)
    }

    func setSymbol(_ name: String, label: String) {
        image = Theme.symbol(name, label)
        toolTip = label
        setAccessibilityLabel(label)
    }

    override var intrinsicContentSize: NSSize {
        var s = super.intrinsicContentSize
        if !title.isEmpty { s.width += 12 } // breathing room around icon + text
        s.width = max(s.width, Theme.hitTarget)
        s.height = Theme.hitTarget
        return s
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = trackingArea { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(t)
        trackingArea = t
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override var isHighlighted: Bool { didSet { updateBackground() } }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); updateBackground() }

    private func updateBackground() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = (isHighlighted ? Theme.pressed : hovering ? Theme.hover : .clear).cgColor
        }
    }
}

/// The ink capsule: status dot + short status text.
final class StatusPill: NSView {
    let dot = NSView()
    let label = NSTextField(labelWithString: "Idle")

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 4.5
        dot.translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = Theme.onInk
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentCompressionResistancePriority(.init(100), for: .horizontal)
        addSubview(dot)
        addSubview(label)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 24),
            dot.widthAnchor.constraint(equalToConstant: 9),
            dot.heightAnchor.constraint(equalToConstant: 9),
            dot.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            dot.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setContentHuggingPriority(.init(700), for: .horizontal)
        setContentCompressionResistancePriority(.init(150), for: .horizontal)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }

    required init?(coder: NSCoder) { fatalError() }

    func set(_ text: String, color: NSColor) {
        if label.stringValue != text { label.stringValue = text }
        toolTip = text
        setAccessibilityLabel(text)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            dot.layer?.backgroundColor = color.cgColor
            layer?.backgroundColor = Theme.ink.cgColor
        }
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        label.textColor = Theme.onInk
        effectiveAppearance.performAsCurrentDrawingAppearance { layer?.backgroundColor = Theme.ink.cgColor }
    }
}

/// Box header: close · status · (compact preview) · voice/language · pause · stop · mute |
/// new reply · keep as note · more. Drag to move; double-click to make the box compact.
final class BoxHeader: NSView {
    let closeButton = HeaderButton(symbol: "xmark", label: "Close box (⌘W)")
    let pill = StatusPill()
    let previewLabel = NSTextField(labelWithString: "")
    let voiceButton = HeaderButton(symbol: "waveform", label: "Voice and language", title: "Auto")
    let pauseButton = HeaderButton(symbol: "pause.fill", label: "Pause speech (⇧⌘P)")
    let stopButton = HeaderButton(symbol: "stop.fill", label: "Stop speaking and skip the rest of this reply (⌘.)")
    let muteButton = HeaderButton(symbol: "speaker.wave.2.fill", label: "Mute this box (⇧⌘M)")
    let newReplyButton = HeaderButton(symbol: "square.and.pencil", label: "New reply: clear the box, keeping this text in Earlier Replies (⌘K)")
    let noteButton = HeaderButton(symbol: "pin", label: "Keep as note: move this text to a note behind the box and start fresh (⇧⌘K)")
    let moreButton = HeaderButton(symbol: "ellipsis.circle", label: "Box options")
    private let divider = NSBox()
    private let spacer = NSView()
    var onDoubleClick: (() -> Void)?

    /// Buttons that only make sense in a speaking box (hidden in a note).
    var speechControls: [NSView] { [voiceButton, pauseButton, stopButton, muteButton, divider, newReplyButton, noteButton] }
    var allButtons: [HeaderButton] { [closeButton, voiceButton, pauseButton, stopButton, muteButton, newReplyButton, noteButton, moreButton] }

    override init(frame: NSRect) {
        super.init(frame: frame)
        closeButton.image = Theme.symbol("xmark", "Close box (⌘W)", size: 12)
        previewLabel.font = .systemFont(ofSize: 13)
        previewLabel.textColor = .labelColor
        previewLabel.lineBreakMode = .byTruncatingTail
        previewLabel.isHidden = true
        previewLabel.setContentHuggingPriority(.init(2), for: .horizontal)
        previewLabel.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        spacer.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        divider.boxType = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false
        divider.heightAnchor.constraint(equalToConstant: 18).isActive = true
        divider.widthAnchor.constraint(equalToConstant: 1).isActive = true

        let stack = NSStackView(views: [closeButton, pill, previewLabel, spacer, voiceButton, pauseButton, stopButton,
                                        muteButton, divider, newReplyButton, noteButton, moreButton])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = Theme.spacing
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 8)
        stack.setCustomSpacing(8, after: closeButton)
        stack.setCustomSpacing(8, after: pill)
        stack.setCustomSpacing(Theme.groupSpacing, after: muteButton)
        stack.setCustomSpacing(Theme.groupSpacing, after: divider)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Language shown on the voice button ("Auto", "EN", "PT"); hidden when the box is narrow.
    private(set) var voiceTitle = "Auto"

    func setVoiceTitle(_ t: String) {
        voiceTitle = t
        applyVoiceTitle()
    }

    private func applyVoiceTitle() {
        let want = bounds.width > 0 && bounds.width < Theme.compactHeaderWidth ? "" : voiceTitle
        guard voiceButton.title != want else { return }
        voiceButton.title = want
        voiceButton.imagePosition = want.isEmpty ? .imageOnly : .imageLeading
        voiceButton.invalidateIntrinsicContentSize()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        applyVoiceTitle()
    }

    func showCompactPreview(_ on: Bool) {
        previewLabel.isHidden = !on
        spacer.isHidden = on
    }

    func setNoteMode(_ on: Bool) {
        for v in speechControls { v.isHidden = on }
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { onDoubleClick?(); return }
        window?.performDrag(with: event)
    }
}
