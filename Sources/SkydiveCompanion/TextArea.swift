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

