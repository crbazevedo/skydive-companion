import AppKit
import CompanionCore

/// Fonts/colours for one text size.
struct StyleTheme {
    let size: CGFloat
    let base: NSFont, bold: NSFont, italic: NSFont, mono: NSFont
    let h1: NSFont, h2: NSFont, h3: NSFont
    let text = NSColor.labelColor
    let dim = NSColor.tertiaryLabelColor
    let secondary = NSColor.secondaryLabelColor
    let accent = NSColor.controlAccentColor
    let link = NSColor.linkColor
    let codeBG = NSColor.secondaryLabelColor.withAlphaComponent(0.10)
    let para: NSParagraphStyle

    init(size: CGFloat) {
        self.size = size
        base = NSFont.systemFont(ofSize: size)
        bold = NSFont.boldSystemFont(ofSize: size)
        italic = NSFontManager.shared.convert(base, toHaveTrait: .italicFontMask)
        mono = NSFont.monospacedSystemFont(ofSize: size * 0.92, weight: .regular)
        h1 = NSFont.systemFont(ofSize: size * 1.45, weight: .bold)
        h2 = NSFont.systemFont(ofSize: size * 1.25, weight: .bold)
        h3 = NSFont.systemFont(ofSize: size * 1.1, weight: .semibold)
        let p = NSMutableParagraphStyle()
        p.lineHeightMultiple = 1.15
        p.paragraphSpacing = size * 0.35
        para = p
    }

    var baseAttributes: [NSAttributedString.Key: Any] { [.font: base, .foregroundColor: text, .paragraphStyle: para] }
}

/// Live, non-destructive Markdown styling: characters are never changed (so typing,
/// edits and speech ranges stay exact); markers are dimmed and content is styled.
enum MarkdownStyler {
    static func restyle(_ ts: NSTextStorage, from: Int, theme: StyleTheme) {
        let s = ts.string as NSString
        let n = s.length
        guard n > 0 else { return }
        let start = TextChunker.lineStart(s, min(max(0, from), n))
        var inCode = TextChunker.codeOpen(s, before: start)
        ts.beginEditing()
        ts.setAttributes(theme.baseAttributes, range: NSRange(location: start, length: n - start))
        var ls = start
        while ls < n {
            let le = TextChunker.lineEnd(s, ls, n)
            let line = NSRange(location: ls, length: le - ls)
            let para = NSRange(location: ls, length: min(le + 1, n) - ls)
            let isFence = TextChunker.isFenceLine(s, ls, le)
            if isFence || inCode {
                ts.addAttributes([.font: theme.mono, .backgroundColor: theme.codeBG], range: para)
                if isFence {
                    ts.addAttribute(.foregroundColor, value: theme.dim, range: line)
                    inCode.toggle()
                }
            } else if line.length > 0 {
                styleLine(ts, s, line, para, theme)
            }
            ls = le + 1
        }
        ts.endEditing()
    }

    private static func styleLine(_ ts: NSTextStorage, _ s: NSString, _ line: NSRange, _ para: NSRange, _ th: StyleTheme) {
        let end = NSMaxRange(line)
        var p = line.location
        while p < end && (s.character(at: p) == 32 || s.character(at: p) == 9) { p += 1 }
        guard p < end else { return }
        let c = s.character(at: p)

        // Horizontal rule
        let trimmed = s.substring(with: NSRange(location: p, length: end - p)).replacingOccurrences(of: " ", with: "")
        if trimmed.count >= 3, Set(trimmed) == ["-"] || Set(trimmed) == ["*"] || Set(trimmed) == ["_"] {
            ts.addAttribute(.foregroundColor, value: th.dim, range: line)
            return
        }
        // Heading
        if c == 35 {
            var h = p
            while h < end && s.character(at: h) == 35 { h += 1 }
            let level = h - p
            if level <= 6 && (h == end || s.character(at: h) == 32) {
                let font = level == 1 ? th.h1 : (level == 2 ? th.h2 : th.h3)
                ts.addAttribute(.font, value: font, range: line)
                ts.addAttribute(.foregroundColor, value: th.dim, range: NSRange(location: p, length: min(h + 1, end) - p))
                inline(ts, s, NSRange(location: h, length: end - h), th, font)
                return
            }
        }
        // Block quote
        var baseFont = th.base
        if c == 62 {
            baseFont = th.italic
            ts.addAttributes([.foregroundColor: th.secondary, .font: th.italic], range: line)
            ts.addAttribute(.foregroundColor, value: th.dim, range: NSRange(location: p, length: 1))
        }
        // List marker → hanging indent so wrapped lines align with the text
        var markerEnd: Int?
        if (c == 45 || c == 42 || c == 43 || c == 0x2022) && p + 1 < end && s.character(at: p + 1) == 32 {
            markerEnd = p + 2
        } else if c >= 48 && c <= 57 {
            var d = p
            while d < end && s.character(at: d) >= 48 && s.character(at: d) <= 57 { d += 1 }
            if d + 1 < end && (s.character(at: d) == 46 || s.character(at: d) == 41) && s.character(at: d + 1) == 32 { markerEnd = d + 2 }
        }
        if let m = markerEnd {
            ts.addAttribute(.foregroundColor, value: th.accent, range: NSRange(location: p, length: m - p - 1))
            let prefix = s.substring(with: NSRange(location: line.location, length: m - line.location))
            let width = (prefix as NSString).size(withAttributes: [.font: th.base]).width
            if let ps = th.para.mutableCopy() as? NSMutableParagraphStyle {
                ps.headIndent = width
                ts.addAttribute(.paragraphStyle, value: ps, range: para)
            }
        }
        let from = markerEnd ?? p
        inline(ts, s, NSRange(location: from, length: end - from), th, baseFont)
    }

    private static func find(_ s: NSString, _ ch: unichar, _ from: Int, _ to: Int) -> Int? {
        var i = from
        while i < to { if s.character(at: i) == ch { return i }; i += 1 }
        return nil
    }

    private static func findPair(_ s: NSString, _ ch: unichar, _ from: Int, _ to: Int) -> Int? {
        var i = from
        while i + 1 < to { if s.character(at: i) == ch && s.character(at: i + 1) == ch { return i }; i += 1 }
        return nil
    }

    private static func hasPrefix(_ s: NSString, _ i: Int, _ p: String) -> Bool {
        let n = (p as NSString).length
        return i + n <= s.length && s.substring(with: NSRange(location: i, length: n)) == p
    }

    private static func inline(_ ts: NSTextStorage, _ s: NSString, _ r: NSRange, _ th: StyleTheme, _ baseFont: NSFont) {
        var i = r.location
        let end = NSMaxRange(r)
        let dim: (Int, Int) -> Void = { a, len in ts.addAttribute(.foregroundColor, value: th.dim, range: NSRange(location: a, length: len)) }
        while i < end {
            let c = s.character(at: i)
            if c == 96, let close = find(s, 96, i + 1, end) {                       // `code`
                ts.addAttributes([.font: th.mono, .backgroundColor: th.codeBG], range: NSRange(location: i, length: close + 1 - i))
                dim(i, 1); dim(close, 1)
                i = close + 1; continue
            }
            if (c == 42 || c == 95) && i + 1 < end && s.character(at: i + 1) == c,
               let close = findPair(s, c, i + 2, end), close > i + 2 {               // **bold** / __bold__
                let boldFont = NSFontManager.shared.convert(baseFont, toHaveTrait: .boldFontMask)
                ts.addAttribute(.font, value: boldFont, range: NSRange(location: i + 2, length: close - i - 2))
                dim(i, 2); dim(close, 2)
                i = close + 2; continue
            }
            if c == 42 && i + 1 < end && !TextChunker.isSpace(s.character(at: i + 1)),
               let close = find(s, 42, i + 1, end), close > i + 1,
               !TextChunker.isSpace(s.character(at: close - 1)) {                    // *italic*
                ts.addAttribute(.font, value: NSFontManager.shared.convert(baseFont, toHaveTrait: .italicFontMask),
                                range: NSRange(location: i + 1, length: close - i - 1))
                dim(i, 1); dim(close, 1)
                i = close + 1; continue
            }
            if c == 91, let rb = find(s, 93, i + 1, end), rb + 1 < end, s.character(at: rb + 1) == 40,
               let rp = find(s, 41, rb + 2, end) {                                   // [text](url)
                ts.addAttribute(.foregroundColor, value: th.link, range: NSRange(location: i + 1, length: rb - i - 1))
                dim(i, 1); dim(rb, rp - rb + 1)
                i = rp + 1; continue
            }
            if c == 104 && (hasPrefix(s, i, "http://") || hasPrefix(s, i, "https://")) {   // bare URL
                var j = i
                while j < end && !TextChunker.isSpace(s.character(at: j)) { j += 1 }
                ts.addAttributes([.foregroundColor: th.link, .underlineStyle: NSUnderlineStyle.single.rawValue],
                                 range: NSRange(location: i, length: j - i))
                i = j; continue
            }
            i += 1
        }
    }
}
