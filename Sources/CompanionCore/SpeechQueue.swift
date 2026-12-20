import Foundation

public protocol SpeechItemOwner: AnyObject {
    func speechItemStarted(_ item: SpeechItem)
    func speechItemFinished(_ item: SpeechItem)
    func speechItemCancelled(_ item: SpeechItem)
}

/// One chunk of text to speak. Owned by the box (ReplyTracker) that committed it.
public final class SpeechItem {
    public let id: Int
    public let boxID: Int
    public let text: String
    public let language: SpeechLanguage
    public weak var owner: SpeechItemOwner?
    /// Engine to use if it can (keeps one voice for a whole reply); nil means normal order.
    public var preferredEngine: String?
    /// Which reply this chunk belongs to ("box:reply"); empty for samples.
    public var replyKey = ""
    public internal(set) var engineName = ""
    public internal(set) var attempts: [String] = []

    public init(id: Int, boxID: Int, text: String, language: SpeechLanguage, owner: SpeechItemOwner?) {
        self.id = id; self.boxID = boxID; self.text = text; self.language = language; self.owner = owner
    }
}

public protocol SpeechEngineSink: AnyObject {
    func engineDidStart(_ engine: SpeechEngine, itemID: Int)
    func engineDidFinish(_ engine: SpeechEngine, itemID: Int)
    func engineDidFail(_ engine: SpeechEngine, itemID: Int, reason: String)
}

/// A speech backend. The queue hands it one item at a time; it must report start and
/// finish (or fail) for that item, and must stay silent about an item after `stop()`.
public protocol SpeechEngine: AnyObject {
    var name: String { get }
    var sink: SpeechEngineSink? { get set }
    func canSpeak(_ item: SpeechItem) -> Bool
    /// Optional look-ahead (e.g. synthesize the next chunk while the current one plays).
    func prepare(_ item: SpeechItem)
    func discard(itemID: Int)
    func speak(_ item: SpeechItem)
    /// Stop the current item now. Must also clear any paused state.
    func stop()
    func pause()
    func resume()
}

/// Single global, ordered speech queue shared by all boxes (one voice at a time).
public final class SpeechQueue: SpeechEngineSink {
    public var engines: [SpeechEngine] { didSet { for e in engines { e.sink = self } } }
    public private(set) var pending: [SpeechItem] = []
    public private(set) var current: SpeechItem?
    private var currentEngine: SpeechEngine?
    public private(set) var currentStarted = false
    public private(set) var paused = false
    public private(set) var muted = false
    public var lookahead = 2
    public var onChange: (() -> Void)?
    public let log: EventLog
    private var nextID = 1
    private let trackers = NSHashTable<ReplyTracker>.weakObjects()
    private var deferredSample: SpeechItem?

    func register(_ tracker: ReplyTracker) { trackers.add(tracker) }

    public init(engines: [SpeechEngine], log: EventLog) {
        self.engines = engines
        self.log = log
        for e in engines { e.sink = self }
    }

    public func makeID() -> Int { defer { nextID += 1 }; return nextID }
    public var isIdle: Bool { current == nil && pending.isEmpty }

    /// Only new typing takes priority. An idle timer or a correction can never win it back.
    func prioritizePausedReply(_ tracker: ReplyTracker) {
        let key = tracker.replyKey
        guard paused, !muted, current?.replyKey != key,
              !pending.contains(where: { $0.replyKey == key }) else { return }
        // Include boxes whose text has not reached the queue yet.
        for other in trackers.allObjects where other !== tracker {
            other.skipPendingText()
        }
        if current != nil || !pending.isEmpty {
            cancel(reason: "superseded-while-paused") { !$0.replyKey.isEmpty && $0.replyKey != key }
        }
    }

    /// A loading sample stays outside playback but participates in the same cancellation
    /// rules as queued audio (Stop, Mute, closing its box or requesting another sample).
    public func requestSample(_ item: SpeechItem, waitForEngine: Bool) {
        guard !muted else { return }
        cancel(reason: "sample-replaced") { $0.owner == nil }
        if waitForEngine { deferredSample = item } else { enqueue(item) }
    }

    public func resolveSample(ready: Bool) {
        guard let item = deferredSample else { return }
        deferredSample = nil
        if ready { enqueue(item) }
    }

    public func enqueue(_ item: SpeechItem) {
        guard !muted else {
            item.owner?.speechItemCancelled(item)
            return
        }
        pending.append(item)
        log.log("enqueue", ["id": item.id, "box": item.boxID, "queued": pending.count])
        pump()
        prepareAhead()
        onChange?()
    }

    public func cancel(reason: String, where pred: (SpeechItem) -> Bool) {
        if let sample = deferredSample, pred(sample) { deferredSample = nil }
        var removed: [SpeechItem] = []
        pending.removeAll { item in
            if pred(item) { removed.append(item); return true }
            return false
        }
        for it in removed {
            for e in engines { e.discard(itemID: it.id) }
            log.log("cancel", ["id": it.id, "box": it.boxID, "reason": reason, "was": "queued", "text": it.text])
            it.owner?.speechItemCancelled(it)
        }
        if let c = current, pred(c) {
            let e = currentEngine
            let wasStarted = currentStarted
            current = nil; currentEngine = nil; currentStarted = false
            e?.stop()
            log.log("cancel", ["id": c.id, "box": c.boxID, "reason": reason,
                               "was": wasStarted ? "speaking" : "starting", "text": c.text])
            c.owner?.speechItemCancelled(c)
        }
        pump()
        prepareAhead()
        onChange?()
    }

    public func retire(_ engine: SpeechEngine) {
        // cancel() pumps synchronously. Never give prepared audio back to a retiring player.
        engines.removeAll { $0 === engine }
        resolveSample(ready: false)
        if currentEngine === engine, let active = current {
            cancel(reason: "engine-changed") { $0 === active }
        }
    }

    public func cancelAll(reason: String) { cancel(reason: reason) { _ in true } }

    public func setMuted(_ m: Bool) {
        guard m != muted else { return }
        // The idle timer can still hold text that never reached the queue.
        if !m { for tracker in trackers.allObjects { tracker.skipPendingText() } }
        muted = m
        log.log(m ? "mute-all" : "unmute-all")
        if m { cancelAll(reason: "mute-all") } else { onChange?() }
    }

    public func pause() {
        guard !paused else { return }
        paused = true
        currentEngine?.pause()
        log.log("pause", ["id": current?.id ?? -1])
        onChange?()
    }

    public func resume() {
        guard paused else { return }
        paused = false
        currentEngine?.resume()
        log.log("resume", ["id": current?.id ?? -1])
        pump()
        onChange?()
    }

    private func pump() {
        guard current == nil, !paused, !muted, !pending.isEmpty else { return }
        start(pending.removeFirst())
    }

    private func engine(for item: SpeechItem) -> SpeechEngine? {
        if let p = item.preferredEngine,
           let e = engines.first(where: { $0.name == p && !item.attempts.contains($0.name) && $0.canSpeak(item) }) {
            return e
        }
        return engines.first { !item.attempts.contains($0.name) && $0.canSpeak(item) }
    }

    private func start(_ item: SpeechItem) {
        guard let engine = engine(for: item) else {
            log.log("drop", ["id": item.id, "box": item.boxID, "attempts": item.attempts.joined(separator: ",")])
            item.owner?.speechItemCancelled(item)
            pump()
            return
        }
        item.attempts.append(engine.name)
        item.engineName = engine.name
        current = item; currentEngine = engine; currentStarted = false
        log.log("speak", ["id": item.id, "box": item.boxID, "engine": engine.name, "text": item.text, "lang": item.language.rawValue])
        engine.speak(item)
    }

    private func prepareAhead() {
        for item in pending.prefix(lookahead) { engine(for: item)?.prepare(item) }
    }

    // MARK: SpeechEngineSink

    public func engineDidStart(_ engine: SpeechEngine, itemID: Int) {
        guard let c = current, c.id == itemID, engine === currentEngine else { return }
        currentStarted = true
        log.log("start", ["id": c.id, "box": c.boxID, "engine": engine.name, "text": c.text])
        c.owner?.speechItemStarted(c)
        onChange?()
    }

    public func engineDidFinish(_ engine: SpeechEngine, itemID: Int) {
        guard let c = current, c.id == itemID, engine === currentEngine else { return }
        current = nil; currentEngine = nil; currentStarted = false
        log.log("finish", ["id": c.id, "box": c.boxID, "engine": engine.name])
        c.owner?.speechItemFinished(c)
        pump()
        prepareAhead()
        onChange?()
    }

    public func engineDidFail(_ engine: SpeechEngine, itemID: Int, reason: String) {
        guard let c = current, c.id == itemID, engine === currentEngine else { return }
        let wasStarted = currentStarted
        current = nil; currentEngine = nil; currentStarted = false
        log.log("engine-fail", ["id": c.id, "engine": engine.name, "reason": reason, "started": wasStarted])
        if wasStarted {
            // Part of it was already heard: never repeat it on another engine.
            c.owner?.speechItemFinished(c)
            pump()
        } else if paused {
            pending.insert(c, at: 0)
        } else {
            start(c) // next engine in preference order (native fallback)
        }
        prepareAhead()
        onChange?()
    }
}
