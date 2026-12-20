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

// MARK: Speech highlight (a view under the text, redrawn on every change)

typeText(tv, "\nThe second line is here.\nThe third line is here.")
let text = tv.string as NSString
let line2 = text.range(of: "The second line is here.")
let line3 = text.range(of: "The third line is here.")
let hl = TextArea.installHighlight(in: tv)
check("highlight view sits under the text", tv.subviews.first === hl && hl.hitTest(NSPoint(x: 5, y: 5)) == nil,
      "subviews: \(tv.subviews.map { String(describing: type(of: $0)) })")
hl.setRange(line2)
let r2 = hl.rects
hl.setRange(line3)
let r3 = hl.rects
check("highlight moves to the next sentence with no text change", !r2.isEmpty && !r3.isEmpty && r3[0].minY > r2[0].minY,
      "line 2 y \(r2.first.map { Int($0.minY) } ?? -1), line 3 y \(r3.first.map { Int($0.minY) } ?? -1)")
check("highlight stays inside the visible width", r3.allSatisfy { $0.maxX <= clip.bounds.width + 0.5 && $0.minX >= 0 },
      "\(r3.map { Int($0.maxX) }) vs \(Int(clip.bounds.width))")
let bmp = hl.bitmapImageRepForCachingDisplay(in: hl.bounds)!
hl.cacheDisplay(in: hl.bounds, to: bmp)
let scale = CGFloat(bmp.pixelsWide) / hl.bounds.width
let mid = NSPoint(x: r3[0].midX * scale, y: r3[0].midY * scale)
let inside = bmp.colorAt(x: Int(mid.x), y: Int(mid.y))?.alphaComponent ?? 0
let r2mid = NSPoint(x: r2[0].midX * scale, y: r2[0].midY * scale)
let outside = bmp.colorAt(x: Int(r2mid.x), y: Int(r2mid.y))?.alphaComponent ?? 1
check("highlight is painted on the current sentence only", inside > 0.05 && outside < 0.01,
      "alpha on line 3 \(String(format: "%.2f", inside)), on line 2 \(String(format: "%.2f", outside))")
window.setContentSize(NSSize(width: 300, height: 240))
window.contentView?.layoutSubtreeIfNeeded()
RunLoop.current.run(until: Date().addingTimeInterval(0.1))
check("highlight follows the text after a resize", hl.rects == TextArea.segmentRects(tv, line3) && hl.rects.allSatisfy { $0.maxX <= clip.bounds.width + 0.5 },
      "\(hl.rects.count) rect(s), box \(Int(clip.bounds.width)) pt")
hl.setRange(nil)
check("highlight clears", hl.rects.isEmpty, "")

// MARK: Header (Theme + BoxHeader): targets, no overlap, clicks land under the transparent title bar

func headerPanel(width: CGFloat) -> (NSPanel, BoxHeader) {
    let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: width, height: 300),
                    styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: true)
    p.titleVisibility = .hidden
    p.titlebarAppearsTransparent = true
    for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { p.standardWindowButton(b)?.isHidden = true }
    let content = Theme.makeBackground()
    let h = BoxHeader()
    h.translatesAutoresizingMaskIntoConstraints = false
    content.addSubview(h)
    NSLayoutConstraint.activate([
        h.topAnchor.constraint(equalTo: content.topAnchor),
        h.leadingAnchor.constraint(equalTo: content.leadingAnchor),
        h.trailingAnchor.constraint(equalTo: content.trailingAnchor),
        h.heightAnchor.constraint(equalToConstant: Theme.headerHeight),
    ])
    p.contentView = content
    h.pill.set("EN Kokoro af_heart · PT Faber", color: Theme.Status.idle)
    h.setVoiceTitle("Auto")
    content.layoutSubtreeIfNeeded()
    content.layoutSubtreeIfNeeded() // the voice title depends on the header width
    return (p, h)
}

for width in [Theme.minContentWidth, 600] {
    let (p, h) = headerPanel(width: width)
    let visible = h.allButtons.filter { !$0.isHidden }
    let frames = visible.map { $0.convert($0.bounds, to: h) }
    let big = zip(visible, frames).filter { $0.1.width < Theme.hitTarget - 0.5 || $0.1.height < Theme.hitTarget - 0.5 }
    check("\(Int(width)) pt: every button is at least 30 × 30", big.isEmpty,
          big.map { "\($0.0.accessibilityLabel() ?? "?") \(Int($0.1.width))×\(Int($0.1.height))" }.joined(separator: ", "))
    let outside = zip(visible, frames).filter { !h.bounds.insetBy(dx: -0.5, dy: -0.5).contains($0.1) }
    check("\(Int(width)) pt: all buttons fit inside the header", outside.isEmpty,
          outside.map { "\($0.0.accessibilityLabel() ?? "?") \($0.1)" }.joined(separator: ", "))
    var overlaps: [String] = []
    for i in 0..<frames.count { for j in (i + 1)..<frames.count where frames[i].insetBy(dx: 0.5, dy: 0.5).intersects(frames[j]) {
        overlaps.append("\(visible[i].accessibilityLabel() ?? "?") / \(visible[j].accessibilityLabel() ?? "?")") } }
    check("\(Int(width)) pt: no buttons overlap", overlaps.isEmpty, overlaps.joined(separator: ", "))
    let pillW = h.pill.convert(h.pill.bounds, to: h).width
    check("\(Int(width)) pt: status capsule keeps room for text", pillW >= 60, "\(Int(pillW)) pt")
    let narrow = width < Theme.compactHeaderWidth
    check("\(Int(width)) pt: voice button shows \(narrow ? "only its icon" : "the language")",
          h.voiceButton.title == (narrow ? "" : "Auto") && h.voiceTitle == "Auto", "title \"\(h.voiceButton.title)\"")
    let icon = h.stopButton.image?.size ?? .zero
    check("\(Int(width)) pt: icons are larger than before (≥ 16 pt symbols)", icon.height >= 15, "stop icon \(icon)")
    // A click on each button must reach that button, even where the transparent title bar is.
    let root = p.contentView!.superview!
    var missed: [String] = []
    for b in visible {
        let pt = b.convert(NSPoint(x: b.bounds.midX, y: b.bounds.midY), to: root)
        var v = root.hitTest(pt)
        while let x = v, x !== b { v = x.superview }
        if v !== b { missed.append("\(b.accessibilityLabel() ?? "?") → \(root.hitTest(pt).map { String(describing: type(of: $0)) } ?? "nil")") }
    }
    check("\(Int(width)) pt: a click on each button reaches it", missed.isEmpty, missed.joined(separator: "; "))
    h.setNoteMode(true)
    p.contentView?.layoutSubtreeIfNeeded()
    check("\(Int(width)) pt: a note shows only close, status and options",
          h.allButtons.filter { !$0.isHidden }.map { $0.accessibilityLabel() ?? "" } == ["Close box (⌘W)", "Box options"], "")
}

// Both Keep as Note and Earlier Replies use this geometry before the cascade offset.
for (panelHeight, expanded, expected) in [(44, 320, 320), (44, 44, 160), (240, 240, 240)] {
    let source = NSRect(x: 10, y: 100, width: 420, height: panelHeight)
    let note = Theme.noteFrame(anchor: source, contentHeight: CGFloat(expanded))
    check("note has readable space from a \(panelHeight) pt box",
          note.height == CGFloat(expected) && note.height > Theme.headerHeight + 2 * Theme.textInset.height
            && note.maxY == source.maxY && note.width == source.width, "\(note)")
}

let visible = NSRect(x: -1440, y: 45, width: 1440, height: 855)
for height in [45, 340] {
    let anchor = NSRect(x: visible.minX + 12, y: visible.minY + 12, width: 480, height: CGFloat(height))
    for step in [CGFloat(24), 72, 120] {
        var note = Theme.noteFrame(anchor: anchor, contentHeight: 340).offsetBy(dx: -step, dy: -step)
        note.origin = Theme.noteOrigin(frame: note, visible: visible)
        check("bottom-left note stays visible (\(height) pt, offset \(step))", visible.contains(note), "\(note)")
    }
}
let interior = NSRect(x: -920, y: 250, width: 480, height: 340)
check("interior note keeps cascade", Theme.noteOrigin(frame: interior, visible: visible) == interior.origin, "")

print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
