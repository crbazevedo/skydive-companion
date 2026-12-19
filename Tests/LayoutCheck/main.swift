// Headless check of the box's text area (TextArea.swift from the app, compiled in).
// Builds the same scroll view + text view in an off-screen window that is never shown.
import AppKit

NSApplication.shared.setActivationPolicy(.prohibited)
var failures = 0
func check(_ name: String, _ ok: Bool, _ detail: String) {
    print((ok ? "PASS  " : "FAIL  ") + name + "  [" + detail + "]")
    if !ok { failures += 1 }
}

func makeWindow(_ scroll: NSScrollView) -> NSWindow {
    let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 240), styleMask: [.titled, .resizable],
                     backing: .buffered, defer: true)
    let content = NSView()
    scroll.translatesAutoresizingMaskIntoConstraints = false
    content.addSubview(scroll)
    NSLayoutConstraint.activate([
        scroll.topAnchor.constraint(equalTo: content.topAnchor, constant: 32),
        scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
        scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
        scroll.bottomAnchor.constraint(equalTo: content.bottomAnchor),
    ])
    w.contentView = content
    content.layoutSubtreeIfNeeded()
    return w
}

func usedWidth(_ tv: NSTextView) -> CGFloat {
    guard let tlm = tv.textLayoutManager else { return -1 }
    tlm.ensureLayout(for: tlm.documentRange)
    return tlm.usageBoundsForTextContainer.maxX
}

func typeText(_ tv: NSTextView, _ s: String) {
    for ch in s {
        tv.insertText(String(ch), replacementRange: tv.selectedRange())
        tv.scrollRangeToVisible(tv.selectedRange()) // what typing does after each key
    }
}

let longLine = "This is one long line typed without a break, https://example.com/a/very/long/path/that/has/no/spaces/at/all/and/keeps/going and then a few more words at the end."

// --- Old setup (before the fix), for comparison
do {
    let scroll = NSScrollView()
    let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: 420, height: 240))
    scroll.hasVerticalScroller = true
    tv.isVerticallyResizable = true
    tv.isHorizontallyResizable = false
    tv.autoresizingMask = [.width]
    tv.textContainer?.widthTracksTextView = true
    tv.textContainer?.containerSize = NSSize(width: scroll.contentSize.width, height: .greatestFiniteMagnitude)
    tv.textContainerInset = NSSize(width: 12, height: 10)
    scroll.documentView = tv
    let w = makeWindow(scroll)
    _ = w
    print("old setup: clip \(scroll.contentView.bounds.width) pt wide, text view \(tv.frame.width) pt, wraps at \(tv.textContainer?.size.width ?? 0) pt")
}

// --- New setup (TextArea.configure, as BoxController uses it)
let scroll = NSScrollView()
let tv = CompanionTextView(frame: NSRect(x: 0, y: 0, width: 420, height: 240))
TextArea.configure(scroll, tv)
tv.textContainerInset = NSSize(width: 14, height: 12)
tv.font = .systemFont(ofSize: 18)
let window = makeWindow(scroll)
let clip = scroll.contentView

func verify(_ label: String) {
    let cw = clip.bounds.width
    let contW = tv.textContainer?.size.width ?? 0
    check("\(label): text view as wide as the box", abs(tv.frame.width - cw) < 0.5, "clip \(cw), text view \(tv.frame.width)")
    check("\(label): no sideways scroll", clip.bounds.origin.x == 0, "x = \(clip.bounds.origin.x)")
    let used = usedWidth(tv)
    check("\(label): text fits the wrap width", used <= contW + 0.5, "used \(String(format: "%.1f", used)) ≤ \(contW)")
}

verify("after layout")
typeText(tv, longLine)
verify("after typing a long line")
check("long line wrapped onto several lines", tv.frame.height > 3 * 18, "text height \(Int(tv.frame.height)) pt")

for width in [300.0, 720.0, 380.0] {
    window.setContentSize(NSSize(width: width, height: 240))
    window.contentView?.layoutSubtreeIfNeeded()
    tv.scrollRangeToVisible(tv.selectedRange())
    verify("resized to \(Int(width))")
}

clip.scroll(to: NSPoint(x: 250, y: 0)); tv.scroll(NSPoint(x: 250, y: 0)); clip.setBoundsOrigin(NSPoint(x: 250, y: 0))
check("forced sideways scroll is refused", clip.bounds.origin.x == 0, "x = \(clip.bounds.origin.x)")

typeText(tv, String(repeating: "\nAnother line to make the box scroll down.", count: 12))
check("box scrolled down while typing", clip.bounds.origin.y > 0, "y = \(Int(clip.bounds.origin.y))")

// Clear, as the box's Clear button does, then the reset the box runs when empty.
if let ts = tv.textStorage {
    let full = NSRange(location: 0, length: ts.length)
    if tv.shouldChangeText(in: full, replacementString: "") { ts.replaceCharacters(in: full, with: ""); tv.didChangeText() }
}
TextArea.scrollToTop(scroll)
check("after clear: back at top-left", clip.bounds.origin == .zero, "origin \(clip.bounds.origin)")
typeText(tv, "New reply starts here and must be fully visible from its first letter.")
verify("new text after clear")
let firstGlyphX: CGFloat = {
    guard let tlm = tv.textLayoutManager else { return -1 }
    var x: CGFloat = -1
    tlm.enumerateTextLayoutFragments(from: tlm.documentRange.location, options: [.ensuresLayout]) { f in
        x = f.layoutFragmentFrame.minX + (f.textLineFragments.first?.typographicBounds.minX ?? 0); return false
    }
    return x
}()
check("first letter is inside the visible area", firstGlyphX >= 0 && firstGlyphX + tv.textContainerInset.width >= clip.bounds.minX,
      "first line starts at x \(firstGlyphX) + inset \(tv.textContainerInset.width); visible from \(clip.bounds.minX)")

print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
