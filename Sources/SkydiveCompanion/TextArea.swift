import AppKit

// The box's text area. Text must always wrap at the visible width: the box never scrolls
// sideways, whatever is typed and however the box is resized.
//
// Earlier bug: the text view was created 440 pt wide while its clip view was still 0 pt
// wide (before Auto Layout ran). Its width autoresizing then added the clip view's growth
// on top (0 → 440 gave 880), so lines wrapped at ~880 pt, ran past the right edge and the
// clip view could stay scrolled to the side, also after clearing.

/// The reply text view. Its width always equals the visible width of its clip view.
final class CompanionTextView: NSTextView {
    /// Esc must not pop up word completions while text is being typed in.
    override func complete(_ sender: Any?) {}

    /// Asked before typed or pasted text goes in. Returns true if it emptied the box first
    /// (a new reply), so the text goes in at the start.
    var onWillInsert: (() -> Bool)?

    override func insertText(_ string: Any, replacementRange: NSRange) {
        if onWillInsert?() == true {
            super.insertText(string, replacementRange: NSRange(location: NSNotFound, length: 0))
        } else {
            super.insertText(string, replacementRange: replacementRange)
        }
    }

    override func paste(_ sender: Any?) {
        _ = onWillInsert?()
        super.paste(sender)
    }

    override func setFrameSize(_ newSize: NSSize) {
        var size = newSize
        if let clip = superview as? NSClipView, clip.bounds.width > 1 { size.width = clip.bounds.width }
        super.setFrameSize(size)
    }
}

/// Clip view that never scrolls sideways and keeps its document exactly as wide as itself.
final class WrapClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var r = super.constrainBoundsRect(proposedBounds)
        r.origin.x = 0
        return r
    }

    /// Every scroll path (typing, find, scroll(to:), trackpad) ends here: keep x at 0.
    override func setBoundsOrigin(_ newOrigin: NSPoint) {
        super.setBoundsOrigin(NSPoint(x: 0, y: newOrigin.y))
    }

    override func scroll(to newOrigin: NSPoint) {
        super.scroll(to: NSPoint(x: 0, y: newOrigin.y))
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        fitDocumentWidth()
    }

    override var documentView: NSView? {
        didSet { fitDocumentWidth() }
    }

    func fitDocumentWidth() {
        guard let doc = documentView, bounds.width > 1, abs(doc.frame.width - bounds.width) > 0.5 else { return }
        doc.setFrameSize(NSSize(width: bounds.width, height: doc.frame.height))
    }
}

enum TextArea {
    /// Wires a text view into a scroll view so it wraps at the visible width and only scrolls vertically.
    static func configure(_ scrollView: NSScrollView, _ tv: CompanionTextView) {
        scrollView.contentView = WrapClipView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.horizontalScrollElasticity = .none
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder

        tv.minSize = NSSize(width: 0, height: 0)
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true
        tv.textContainer?.heightTracksTextView = false
        tv.textContainer?.containerSize = NSSize(width: tv.frame.width, height: .greatestFiniteMagnitude)
        scrollView.documentView = tv
    }

    /// Back to the top-left corner (used when the box is emptied).
    static func scrollToTop(_ scrollView: NSScrollView) {
        scrollView.contentView.scroll(to: .zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }
}

/// Soft rounded highlight behind the sentence being spoken, drawn by a plain view below the
/// text. Every change marks it for redisplay. Before, the highlight was a TextKit 2 rendering
/// attribute, which wasn't always repainted once typing stopped, so it could stay on an earlier
/// sentence while later ones were being spoken.
final class SpeechHighlightView: NSView {
    private(set) var range: NSRange?
    private(set) var rects: [NSRect] = []
    private weak var textView: NSTextView?
    private var recomputeScheduled = false
    var color: NSColor = .controlAccentColor.withAlphaComponent(0.22) { didSet { needsDisplay = true } }

    init(textView: NSTextView) {
        self.textView = textView
        super.init(frame: textView.bounds)
        autoresizingMask = [.width, .height]
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil } // clicks go to the text

    /// Sentence being spoken (nil: none). Recomputed and repainted right away.
    func setRange(_ r: NSRange?) {
        range = r
        recompute()
    }

    func recompute() {
        let new = range.map { TextArea.segmentRects(textView, $0) } ?? []
        if new != rects {
            if !rects.isEmpty { setNeedsDisplay(union(rects)) }
            rects = new
            if !rects.isEmpty { setNeedsDisplay(union(rects)) }
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        // Text reflows when the box is resized; recompute after this layout pass.
        guard !recomputeScheduled, range != nil else { return }
        recomputeScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.recomputeScheduled = false
            self?.recompute()
        }
    }

    private func union(_ rs: [NSRect]) -> NSRect { rs.dropFirst().reduce(rs[0]) { $0.union($1) }.insetBy(dx: -4, dy: -2) }

    override func draw(_ dirtyRect: NSRect) {
        color.setFill()
        for r in rects where r.intersects(dirtyRect) {
            NSBezierPath(roundedRect: r.insetBy(dx: -3, dy: -1), xRadius: 5, yRadius: 5).fill()
        }
    }
}

extension TextArea {
    /// Adds the highlight view under the text of `tv`.
    static func installHighlight(in tv: NSTextView) -> SpeechHighlightView {
        let hl = SpeechHighlightView(textView: tv)
        tv.addSubview(hl, positioned: .below, relativeTo: nil)
        return hl
    }

    /// Line rectangles of `r` in the text view's coordinates.
    static func segmentRects(_ tv: NSTextView?, _ r: NSRange) -> [NSRect] {
        guard let tv, let tlm = tv.textLayoutManager, let tcs = tv.textContentStorage, r.length > 0,
              NSMaxRange(r) <= (tv.string as NSString).length,
              let st = tcs.location(tcs.documentRange.location, offsetBy: r.location),
              let en = tcs.location(st, offsetBy: r.length),
              let tr = NSTextRange(location: st, end: en) else { return [] }
        tlm.ensureLayout(for: tr)
        let origin = tv.textContainerOrigin
        var rects: [NSRect] = []
        tlm.enumerateTextSegments(in: tr, type: .highlight, options: [.rangeNotRequired]) { _, frame, _, _ in
            if frame.width > 0.5 { rects.append(frame.offsetBy(dx: origin.x, dy: origin.y)) }
            return true
        }
        return rects
    }
}
