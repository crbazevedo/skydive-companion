import Foundation

public protocol ReplyTrackerDelegate: AnyObject {
    func trackerDidChange(_ tracker: ReplyTracker)
}

/// Per-box state machine: turns a stream of text edits into ordered speech chunks.
///
/// Rules:
/// - Text before `committedEnd` has been handled (spoken, queued or deliberately skipped)
///   and is never committed again, so edits to it do not cause repeats.
/// - An edit that touches a chunk that is queued but not yet audible cancels that chunk
///   (and everything queued after it in this box) and re-chunks from there, so the
///   corrected text is what gets spoken.
/// - Audio already heard cannot be taken back; only replacement text typed after it is new.
/// - Deleting the text currently being spoken stops it. Clearing the box stops everything.
public final class ReplyTracker: SpeechItemOwner {
    public struct Segment {
        public let item: SpeechItem
        public var range: NSRange
        public var speaking: Bool
    }

    public let boxID: Int
    public let queue: SpeechQueue
    public var config = ChunkerConfig()
    public var languageMode: LanguageMode = .auto
    public var defaultLanguage: SpeechLanguage = .english { didSet { lastLanguage = defaultLanguage } }
    /// After Stop, text keeps being skipped until the box is cleared, Resume is pressed,
    /// or typing has paused at least this long (treated as the start of a new reply).
    public var replyGap: TimeInterval = 3.0
    public var clock: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    public weak var delegate: ReplyTrackerDelegate?

    public private(set) var text: NSString = ""
    public private(set) var committedEnd = 0
    public private(set) var segments: [Segment] = []
    public private(set) var lastLanguage: SpeechLanguage = .english
    public private(set) var stoppedReply = false
    public private(set) var muted = false
    public private(set) var lastEditTime: TimeInterval = -1_000
    /// Engine that started each language in the current reply. The rest of the reply keeps
    /// it, so a voice that finishes loading mid-reply doesn't switch voices half-way.
    public private(set) var replyEngines: [SpeechLanguage: String] = [:]
    /// Counts replies in this box (a new one after clearing, or after a typing pause).
    public private(set) var replyNumber = 0
    /// Start of IME marked text; never committed while composing.
    public var markedLocation: Int?

    var log: EventLog { queue.log }

    public init(boxID: Int, queue: SpeechQueue) {
        self.boxID = boxID
        self.queue = queue
        queue.register(self)
    }

    public var speakingSegment: Segment? { segments.first(where: { $0.speaking }) }
    public var queuedCount: Int { segments.filter { !$0.speaking }.count }
    var limit: Int { min(text.length, markedLocation ?? text.length) }
    public var hasPendingText: Bool { TextChunker.hasContent(text, committedEnd, limit) }
    public var secondsSinceEdit: TimeInterval { clock() - lastEditTime }

    var replyKey: String { "\(boxID):\(replyNumber)" }

    func skipPendingText() {
        guard committedEnd < text.length else { return }
        committedEnd = text.length
        delegate?.trackerDidChange(self)
    }

    // MARK: Edits

    /// Call after every character change. `editedRange` is in the new text; `delta` is the
    /// change in length (NSTextStorage semantics).
    public func textChanged(to newText: NSString, editedRange: NSRange, changeInLength delta: Int) {
        let now = clock()
        let gap = now - lastEditTime
        lastEditTime = now
        let L = editedRange.location
        let newLen = editedRange.length
        let oldLen = newLen - delta
        let oldEnd = L + oldLen
        text = newText
        log.log("edit", ["box": boxID, "loc": L, "old": oldLen, "new": newLen, "len": newText.length])

        if newText.length == 0 {
            reset(reason: "cleared")
            return
        }
        if stoppedReply && gap >= replyGap {
            stoppedReply = false
            log.log("stop-released", ["box": boxID, "why": "reply-gap"])
        }
        let appended = oldLen == 0 && newLen > 0 && L + newLen == text.length
        if appended && gap >= replyGap && (segments.isEmpty || queue.paused) {
            if !replyEngines.isEmpty || !segments.isEmpty || (queue.paused && committedEnd < L) {
                replyEngines.removeAll()
                replyNumber += 1
            }
            if queue.paused && markedLocation == nil {
                // Drop the previous tail, preserving the newly inserted range.
                committedEnd = L
            }
        }
        if queue.paused && appended && !muted && !stoppedReply && markedLocation == nil
            && TextChunker.hasContent(text, L, limit) {
            queue.prioritizePausedReply(self)
        }

        var rollback: Int?
        var cancelIDs = Set<Int>()
        var kept: [Segment] = []
        for var seg in segments {
            let sLoc = seg.range.location
            let sEnd = NSMaxRange(seg.range)
            if seg.speaking {
                let intersects = L < sEnd && oldEnd > sLoc
                if intersects && L <= sLoc && oldEnd >= sEnd {
                    // The text being spoken was deleted or replaced: stop it.
                    cancelIDs.insert(seg.item.id)
                    rollback = min(rollback ?? L, L)
                    continue
                }
                seg.range = remap(seg.range, L: L, oldEnd: oldEnd, newLen: newLen, delta: delta)
                kept.append(seg)
                continue
            }
            if rollback != nil {
                cancelIDs.insert(seg.item.id)
                continue
            }
            let strict = L < sEnd && oldEnd > sLoc
            let insertBefore = oldLen == 0 && L == sLoc
            let joinBefore = oldLen > 0 && oldEnd == sLoc
            let appendAfter = L == sEnd && !(newLen > 0 && TextChunker.isSpace(newText.character(at: L)))
            if strict || insertBefore || joinBefore || appendAfter {
                cancelIDs.insert(seg.item.id)
                rollback = min(sLoc, L)
                continue
            }
            seg.range = remap(seg.range, L: L, oldEnd: oldEnd, newLen: newLen, delta: delta)
            kept.append(seg)
        }
        segments = kept
        if !cancelIDs.isEmpty {
            queue.cancel(reason: "edited") { cancelIDs.contains($0.id) }
        }

        if let rb = rollback {
            committedEnd = rb
            log.log("rollback", ["box": boxID, "to": rb, "cancelled": cancelIDs.count])
        } else if L >= committedEnd {
            // edit in the pending (not yet committed) text
        } else if oldEnd <= committedEnd {
            committedEnd += delta // edit inside handled text: shift, do not re-speak
        } else {
            committedEnd = L
        }
        committedEnd = max(0, min(committedEnd, text.length))
        scan()
        delegate?.trackerDidChange(self)
    }

    func remap(_ r: NSRange, L: Int, oldEnd: Int, newLen: Int, delta: Int) -> NSRange {
        let s0 = r.location
        let e0 = NSMaxRange(r)
        let s = s0 < L ? s0 : (s0 >= oldEnd ? s0 + delta : L)
        let e = e0 <= L ? e0 : (e0 >= oldEnd ? e0 + delta : L + newLen)
        return NSRange(location: s, length: max(0, e - s))
    }

    public func scan() {
        let r = TextChunker.scan(text, from: committedEnd, to: limit,
                                 engineIdle: queue.isIdle && !queue.paused, config: config)
        apply(r)
    }

    /// Call periodically while text is pending; commits text during typing pauses.
    public func idleTick() {
        guard limit > committedEnd else { return }
        let r = TextChunker.idleFlush(text, from: committedEnd, to: limit, idle: secondsSinceEdit, config: config)
        if !r.chunks.isEmpty {
            apply(r)
            delegate?.trackerDidChange(self)
        }
    }

    /// Speak everything pending now (⌘↩).
    public func flushNow() {
        guard limit > committedEnd else { return }
        let inCode = TextChunker.codeOpen(text, before: TextChunker.lineStart(text, committedEnd))
        let range = NSRange(location: committedEnd, length: limit - committedEnd)
        apply(ChunkResult(chunks: [Chunk(range: range, kind: inCode ? .skip : .speak, reason: "manual")], newEnd: limit))
        delegate?.trackerDidChange(self)
    }

    func apply(_ r: ChunkResult) {
        for ch in r.chunks { commit(ch) }
        committedEnd = max(committedEnd, r.newEnd)
    }

    func commit(_ ch: Chunk) {
        let range = [ch.range.location, ch.range.length]
        guard ch.kind == .speak else {
            log.log("skip", ["box": boxID, "reason": ch.reason, "range": range])
            return
        }
        guard let spoken = SpeechText.speakable(text.substring(with: ch.range)) else {
            log.log("skip", ["box": boxID, "reason": "no-words", "range": range])
            return
        }
        let silencedBy: String? = muted ? "box-muted" : (queue.muted ? "all-muted" : (stoppedReply ? "stopped" : nil))
        if let why = silencedBy {
            log.log("skip", ["box": boxID, "reason": why, "text": spoken, "range": range])
            return
        }
        let end = NSMaxRange(ch.range)
        let context = limit > end ? text.substring(with: NSRange(location: end, length: min(240, limit - end))) : nil
        let lang = language(for: spoken, context: context)
        let item = SpeechItem(id: queue.makeID(), boxID: boxID, text: spoken, language: lang, owner: self)
        item.preferredEngine = replyEngines[lang]
        item.replyKey = replyKey
        segments.append(Segment(item: item, range: ch.range, speaking: false))
        log.log("commit", ["box": boxID, "id": item.id, "reason": ch.reason, "text": spoken, "range": range, "lang": lang.rawValue])
        queue.enqueue(item)
    }

    func language(for s: String, context: String?) -> SpeechLanguage {
        switch languageMode {
        case .english: return .english
        case .portuguese: return .portuguese
        case .auto:
            let l = LanguageGuess.guess(s, context: context, previous: lastLanguage)
            lastLanguage = l
            return l
        }
    }

    // MARK: Controls

    public func reset(reason: String) {
        segments.removeAll()
        queue.cancel(reason: reason) { $0.boxID == self.boxID }
        committedEnd = 0
        stoppedReply = false
        replyEngines.removeAll()
        replyNumber += 1
        // lastLanguage is kept: a short first chunk of the next reply ("Ok.") follows this one.
        log.log("reset", ["box": boxID, "reason": reason])
        delegate?.trackerDidChange(self)
    }

    /// Stop: silence now and skip the rest of the current reply.
    public func stopReply() {
        segments.removeAll()
        queue.cancel(reason: "stop") { $0.boxID == self.boxID }
        committedEnd = text.length
        stoppedReply = true
        log.log("stop", ["box": boxID])
        delegate?.trackerDidChange(self)
    }

    /// Resume after Stop: text typed from now on is spoken (skipped text is not replayed).
    public func releaseStop() {
        guard stoppedReply else { return }
        stoppedReply = false
        log.log("stop-released", ["box": boxID, "why": "resume"])
        delegate?.trackerDidChange(self)
    }

    public func setMuted(_ m: Bool) {
        guard m != muted else { return }
        if !m { skipPendingText() }
        muted = m
        log.log(m ? "mute-box" : "unmute-box", ["box": boxID])
        if m {
            segments.removeAll()
            queue.cancel(reason: "box-muted") { $0.boxID == self.boxID }
        }
        delegate?.trackerDidChange(self)
    }

    // MARK: SpeechItemOwner

    public func speechItemStarted(_ item: SpeechItem) {
        if let i = segments.firstIndex(where: { $0.item.id == item.id }) { segments[i].speaking = true }
        if replyEngines[item.language] == nil, !item.engineName.isEmpty {
            replyEngines[item.language] = item.engineName
            for seg in segments where !seg.speaking && seg.item.language == item.language && seg.item.preferredEngine == nil {
                seg.item.preferredEngine = item.engineName
            }
            log.log("reply-voice", ["box": boxID, "lang": item.language.rawValue, "engine": item.engineName])
        }
        delegate?.trackerDidChange(self)
    }

    public func speechItemFinished(_ item: SpeechItem) {
        segments.removeAll { $0.item.id == item.id }
        delegate?.trackerDidChange(self)
    }

    public func speechItemCancelled(_ item: SpeechItem) {
        segments.removeAll { $0.item.id == item.id }
        delegate?.trackerDidChange(self)
    }
}
