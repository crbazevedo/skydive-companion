import Foundation

/// Tunables for deciding when typed text is "stable enough" to speak.
public struct ChunkerConfig: Equatable {
    /// When nothing is speaking, allow the first chunk to end at a comma/semicolon/colon/dash
    /// once it is at least `firstChunkMinChars` long, so speech starts before the sentence ends.
    public var fastStart = true
    public var firstChunkMinChars = 24
    /// While speech is busy, a run without a sentence end is split at its last clause
    /// boundary once it reaches this many characters…
    public var clauseMaxRun = 140
    /// …or at its last word boundary once it reaches this many.
    public var hardMaxRun = 240
    public var phraseMinChars = 12
    /// Typing pauses: speak a pending sentence that already ends in . ! ? after this long…
    public var idlePunctuation: TimeInterval = 0.45
    /// …speak pending whole words (mid-sentence) after this long (if enabled)…
    public var speakDuringPauses = true
    public var idlePhrase: TimeInterval = 1.4
    /// …and speak everything pending (end of a reply with no final punctuation) after this long.
    public var idleFinal: TimeInterval = 2.6
    public init() {}
}

public struct Chunk: Equatable {
    public enum Kind: String { case speak, skip }
    public var range: NSRange
    public var kind: Kind
    public var reason: String
    public init(range: NSRange, kind: Kind, reason: String) {
        self.range = range; self.kind = kind; self.reason = reason
    }
}

public struct ChunkResult {
    public var chunks: [Chunk]
    /// Everything before this UTF-16 offset is now handled (spoken, queued or skipped).
    public var newEnd: Int
    public init(chunks: [Chunk] = [], newEnd: Int) { self.chunks = chunks; self.newEnd = newEnd }
}

/// Finds stable chunk boundaries in streamed text. Works on UTF-16 offsets so ranges
/// line up with NSTextView/NSTextStorage.
public enum TextChunker {
    static let dot: unichar = 46

    static func isTerminal(_ c: unichar) -> Bool { c == 46 || c == 33 || c == 63 || c == 0x2026 }
    static func isCloser(_ c: unichar) -> Bool {
        switch c {
        case 41, 93, 125, 34, 39, 0x201D, 0x2019, 0xBB, 42, 95, 96: return true
        default: return false
        }
    }
    static func isClause(_ c: unichar) -> Bool { c == 44 || c == 59 || c == 58 || c == 0x2014 || c == 0x2013 }
    public static func isSpace(_ c: unichar) -> Bool {
        c == 32 || c == 9 || c == 10 || c == 13 || c == 0xA0 || c == 0x2028 || c == 0x2029
    }
    public static func isNewline(_ c: unichar) -> Bool { c == 10 || c == 13 || c == 0x2028 || c == 0x2029 }
    static func isAlnum(_ c: unichar) -> Bool {
        if (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) { return true }
        if c < 128 { return false }
        guard let sc = Unicode.Scalar(c) else { return false }
        return CharacterSet.alphanumerics.contains(sc)
    }

    /// Tokens whose trailing "." does not end a sentence (English + Portuguese).
    static let abbreviations: Set<String> = [
        "mr", "mrs", "ms", "dr", "drs", "dra", "sr", "sra", "srta", "jr", "prof", "profa", "st", "vs",
        "e.g", "i.e", "eg", "ie", "approx", "fig", "inc", "ltd", "u.s", "a.m", "p.m", "vol", "pág", "pag",
        "p.ex", "ex", "av", "nº", "cf", "al", "min", "máx", "max", "aprox",
    ]

    public static func lineStart(_ s: NSString, _ i: Int) -> Int {
        var j = min(max(0, i), s.length)
        while j > 0 && !isNewline(s.character(at: j - 1)) { j -= 1 }
        return j
    }

    /// Index of the newline at or after `i` (or `limit` if none).
    public static func lineEnd(_ s: NSString, _ i: Int, _ limit: Int) -> Int {
        var j = i
        while j < limit && !isNewline(s.character(at: j)) { j += 1 }
        return j
    }

    public static func hasContent(_ s: NSString, _ a: Int, _ b: Int) -> Bool {
        var i = max(0, a)
        let e = min(b, s.length)
        while i < e { if isAlnum(s.character(at: i)) { return true }; i += 1 }
        return false
    }

    enum FenceState { case no, maybe, fence }

    static func fenceState(_ s: NSString, _ ls: Int, _ le: Int, complete: Bool) -> FenceState {
        var i = ls
        var spaces = 0
        while i < le && s.character(at: i) == 32 && spaces < 4 { i += 1; spaces += 1 }
        if spaces > 3 { return .no }
        if i >= le { return complete ? .no : .maybe }
        let c0 = s.character(at: i)
        guard c0 == 96 || c0 == 126 else { return .no }
        var n = 0
        while i + n < le && s.character(at: i + n) == c0 { n += 1 }
        if n >= 3 { return .fence }
        return (i + n == le && !complete) ? .maybe : .no
    }

    public static func isFenceLine(_ s: NSString, _ ls: Int, _ le: Int) -> Bool {
        fenceState(s, ls, le, complete: true) == .fence
    }

    /// Whether position `pos` (a line start) lies inside a fenced code block.
    public static func codeOpen(_ s: NSString, before pos: Int) -> Bool {
        var open = false
        var ls = 0
        while ls < pos {
            let le = lineEnd(s, ls, s.length)
            if le >= pos { break }
            if fenceState(s, ls, le, complete: true) == .fence { open.toggle() }
            ls = le + 1
        }
        return open
    }

    static func isAbbreviation(_ s: NSString, dotAt i: Int, lineStart ls: Int) -> Bool {
        var j = i
        while j > ls {
            let c = s.character(at: j - 1)
            if isAlnum(c) || c == dot { j -= 1 } else { break }
        }
        if j == i { return false }
        let token = s.substring(with: NSRange(location: j, length: i - j))
        // "12." at the start of a line is a list marker, not a sentence end.
        var k = ls
        while k < j && (s.character(at: k) == 32 || s.character(at: k) == 9) { k += 1 }
        if k == j && token.allSatisfy({ $0.isNumber }) { return true }
        if token.count == 1, token.first!.isLetter { return true } // initials: "J. Smith"
        return abbreviations.contains(token.lowercased())
    }

    static func firstClause(_ s: NSString, _ a: Int, _ b: Int, minLen: Int) -> Int? {
        var k = a
        while k + 1 < b {
            if isClause(s.character(at: k)) && isSpace(s.character(at: k + 1)) && k + 1 - a >= minLen { return k + 1 }
            k += 1
        }
        return nil
    }

    static func lastClause(_ s: NSString, _ a: Int, _ b: Int, minLen: Int) -> Int? {
        var k = b - 2
        while k >= a {
            if isClause(s.character(at: k)) && isSpace(s.character(at: k + 1)) && k + 1 - a >= minLen { return k + 1 }
            k -= 1
        }
        return nil
    }

    static func lastWordBreak(_ s: NSString, _ a: Int, _ b: Int, minLen: Int) -> Int? {
        var k = b - 1
        while k > a {
            if isSpace(s.character(at: k)) && k - a >= minLen { return k }
            k -= 1
        }
        return nil
    }

    /// Scan the pending region [start, end) and return chunks that are stable now.
    /// - engineIdle: nothing is speaking or queued; enables the early (comma) start.
    public static func scan(_ s: NSString, from start: Int, to end: Int, engineIdle: Bool, config: ChunkerConfig) -> ChunkResult {
        var r = ChunkResult(newEnd: start)
        guard start < end, end <= s.length else { return r }
        var inCode = codeOpen(s, before: lineStart(s, start))
        var pos = start
        var idle = engineIdle

        lineLoop: while pos < end {
            let ls = lineStart(s, pos)
            let le = lineEnd(s, pos, end)
            let complete = le < end

            if ls == pos || inCode {
                switch fenceState(s, ls, le, complete: complete) {
                case .maybe:
                    break lineLoop
                case .fence:
                    if !complete { break lineLoop }
                    inCode.toggle()
                    r.chunks.append(Chunk(range: NSRange(location: pos, length: le + 1 - pos), kind: .skip, reason: "code-fence"))
                    pos = le + 1; r.newEnd = pos
                    continue lineLoop
                case .no:
                    break
                }
            }
            if inCode {
                if !complete { break lineLoop }
                r.chunks.append(Chunk(range: NSRange(location: pos, length: le + 1 - pos), kind: .skip, reason: "code"))
                pos = le + 1; r.newEnd = pos
                continue lineLoop
            }

            // Prose: sentence boundaries inside the line.
            var seg = pos
            var i = pos
            while i < le {
                let c = s.character(at: i)
                if isTerminal(c) {
                    var tEnd = i + 1
                    while tEnd < le && isTerminal(s.character(at: tEnd)) { tEnd += 1 }
                    var j = tEnd
                    while j < le && isCloser(s.character(at: j)) { j += 1 }
                    let spaced = (j < le && isSpace(s.character(at: j))) || (j == le && complete)
                    let singleDot = c == dot && tEnd == i + 1
                    if spaced && !(singleDot && isAbbreviation(s, dotAt: i, lineStart: ls)) {
                        if hasContent(s, seg, j) {
                            r.chunks.append(Chunk(range: NSRange(location: seg, length: j - seg), kind: .speak, reason: "sentence"))
                            idle = false
                        }
                        seg = j; r.newEnd = j
                    }
                    i = j
                    continue
                }
                i += 1
            }

            if complete {
                if hasContent(s, seg, le) {
                    r.chunks.append(Chunk(range: NSRange(location: seg, length: le - seg), kind: .speak, reason: "line"))
                    idle = false
                }
                pos = le + 1; r.newEnd = pos
                continue lineLoop
            }

            // Incomplete last line: optional early starts for long runs.
            if config.fastStart && idle && le - seg >= config.firstChunkMinChars,
               let b = firstClause(s, seg, le, minLen: config.firstChunkMinChars) {
                r.chunks.append(Chunk(range: NSRange(location: seg, length: b - seg), kind: .speak, reason: "fast-clause"))
                seg = b; r.newEnd = b
                idle = false
            }
            while le - seg >= config.clauseMaxRun {
                if let b = lastClause(s, seg, le, minLen: config.phraseMinChars) {
                    r.chunks.append(Chunk(range: NSRange(location: seg, length: b - seg), kind: .speak, reason: "long-clause"))
                    seg = b; r.newEnd = b
                } else if le - seg >= config.hardMaxRun, let b = lastWordBreak(s, seg, le, minLen: config.phraseMinChars) {
                    r.chunks.append(Chunk(range: NSRange(location: seg, length: b - seg), kind: .speak, reason: "long-words"))
                    seg = b; r.newEnd = b
                } else {
                    break
                }
            }
            break lineLoop
        }
        return r
    }

    /// Called while typing is paused. `idle` = seconds since the last edit.
    public static func idleFlush(_ s: NSString, from start: Int, to end: Int, idle: TimeInterval, config: ChunkerConfig) -> ChunkResult {
        var r = ChunkResult(newEnd: start)
        guard start < end, end <= s.length else { return r }
        var last = end - 1
        while last >= start && isSpace(s.character(at: last)) { last -= 1 }
        guard last >= start else { return r }
        let ls = lineStart(s, start)
        let inCode = codeOpen(s, before: ls)
            || (ls == start && fenceState(s, start, lineEnd(s, start, end), complete: false) != .no)
        if inCode {
            if idle >= config.idleFinal {
                r.chunks = [Chunk(range: NSRange(location: start, length: end - start), kind: .skip, reason: "code-unclosed")]
                r.newEnd = end
            }
            return r
        }
        var k = last
        while k > start && isCloser(s.character(at: k)) { k -= 1 }
        let kc = s.character(at: k)
        let endsSentence = isTerminal(kc) && !(kc == dot && isAbbreviation(s, dotAt: k, lineStart: lineStart(s, k)))
        let tailEnd = last + 1
        var chunk: Chunk?
        if idle >= config.idlePunctuation && endsSentence {
            chunk = Chunk(range: NSRange(location: start, length: tailEnd - start), kind: .speak, reason: "pause-punct")
        } else if idle >= config.idleFinal {
            chunk = Chunk(range: NSRange(location: start, length: tailEnd - start), kind: .speak, reason: "pause-final")
        } else if config.speakDuringPauses && idle >= config.idlePhrase,
                  let b = lastWordBreak(s, start, tailEnd, minLen: config.phraseMinChars) {
            chunk = Chunk(range: NSRange(location: start, length: b - start), kind: .speak, reason: "pause-phrase")
        }
        if var c = chunk {
            if !hasContent(s, c.range.location, NSMaxRange(c.range)) { c.kind = .skip }
            r.chunks = [c]
            r.newEnd = NSMaxRange(c.range)
        }
        return r
    }
}
