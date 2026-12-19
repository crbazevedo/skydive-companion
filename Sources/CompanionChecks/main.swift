import Foundation
import CompanionCore

// Deterministic checks of the chunking / queue / edit rules with a fake engine and a fake clock.
// Run: swift run CompanionChecks   (or scripts/build.sh then .build/release/CompanionChecks)

var failures = 0
var passes = 0
func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
    if ok { passes += 1; print("PASS  \(name)") } else { failures += 1; print("FAIL  \(name)  \(detail())") }
}

final class FakeEngine: SpeechEngine {
    let name: String
    weak var sink: SpeechEngineSink?
    var supports: (SpeechItem) -> Bool = { _ in true }
    var failNext = false
    var current: SpeechItem?
    var started: [String] = []
    var stops = 0
    init(_ name: String) { self.name = name }
    func canSpeak(_ item: SpeechItem) -> Bool { supports(item) }
    func prepare(_ item: SpeechItem) {}
    func discard(itemID: Int) {}
    func speak(_ item: SpeechItem) {
        if failNext { failNext = false; sink?.engineDidFail(self, itemID: item.id, reason: "test"); return }
        current = item
        started.append(item.text)
        sink?.engineDidStart(self, itemID: item.id)
    }
    func finish() { guard let c = current else { return }; current = nil; sink?.engineDidFinish(self, itemID: c.id) }
    func finishAll() { var n = 0; while current != nil && n < 100 { finish(); n += 1 } }
    func stop() { current = nil; stops += 1 }
    func pause() {}
    func resume() {}
}

var clockNow: TimeInterval = 100

final class Doc {
    let s = NSMutableString()
    let tracker: ReplyTracker
    init(_ tracker: ReplyTracker) { self.tracker = tracker; tracker.clock = { clockNow } }
    func notify(_ r: NSRange, _ delta: Int) {
        tracker.textChanged(to: NSString(string: s as String), editedRange: r, changeInLength: delta)
    }
    func type(_ str: String, dt: TimeInterval = 0.03) {
        for ch in str {
            clockNow += dt
            let x = String(ch) as NSString
            let loc = s.length
            s.insert(x as String, at: loc)
            notify(NSRange(location: loc, length: x.length), x.length)
        }
    }
    func backspace(_ n: Int, dt: TimeInterval = 0.04) {
        for _ in 0..<n { clockNow += dt; let loc = s.length - 1; s.deleteCharacters(in: NSRange(location: loc, length: 1)); notify(NSRange(location: loc, length: 0), -1) }
    }
    func replace(_ r: NSRange, with x: String) {
        clockNow += 0.05
        s.replaceCharacters(in: r, with: x)
        notify(NSRange(location: r.location, length: (x as NSString).length), (x as NSString).length - r.length)
    }
    func clear() { replace(NSRange(location: 0, length: s.length), with: "") }
    func pause(_ seconds: TimeInterval) {
        let end = clockNow + seconds
        while clockNow < end { clockNow += 0.1; tracker.idleTick() }
    }
}

var keepAlive: [AnyObject] = [] // optimized builds may release a world after its last use

func makeWorld(boxes: Int = 1) -> (SpeechQueue, FakeEngine, [Doc]) {
    let e = FakeEngine("fake")
    let log = EventLog(); log.echo = ProcessInfo.processInfo.environment["CHECKS_VERBOSE"] != nil
    let q = SpeechQueue(engines: [e], log: log)
    keepAlive.append(q)
    let docs = (0..<boxes).map { i -> Doc in
        let t = ReplyTracker(boxID: i + 1, queue: q)
        t.languageMode = .english
        return Doc(t)
    }
    return (q, e, docs)
}

func texts(_ s: NSString, _ r: ChunkResult) -> [String] { r.chunks.filter { $0.kind == .speak }.map { s.substring(with: $0.range) } }

// MARK: Chunker
do {
    let cfg = ChunkerConfig()
    var s: NSString = "Hello, friend. This is"
    var r = TextChunker.scan(s, from: 0, to: s.length, engineIdle: false, config: cfg)
    check("sentence boundary needs following space", texts(s, r) == ["Hello, friend."] && r.newEnd == 14, "\(texts(s, r)) \(r.newEnd)")

    s = "Dr. Smith arrived at 3.14 p.m. today. Next"
    r = TextChunker.scan(s, from: 0, to: s.length, engineIdle: false, config: cfg)
    check("abbreviations and decimals do not split", texts(s, r) == ["Dr. Smith arrived at 3.14 p.m. today."], "\(texts(s, r))")

    s = "1. First item\n2. Second"
    r = TextChunker.scan(s, from: 0, to: s.length, engineIdle: false, config: cfg)
    check("numbered list line is one chunk", texts(s, r) == ["1. First item"] && r.newEnd == 14, "\(texts(s, r))")

    s = "Intro line\n```\nlet x = 1. y\n```\nAfter. "
    r = TextChunker.scan(s, from: 0, to: s.length, engineIdle: false, config: cfg)
    check("fenced code is skipped", texts(s, r) == ["Intro line", "After."] && r.chunks.filter { $0.kind == .skip }.count == 3, "\(texts(s, r))")

    s = "Here is a quick summary of the three changes, which I made"
    r = TextChunker.scan(s, from: 0, to: s.length, engineIdle: true, config: cfg)
    check("fast start at a clause when idle", texts(s, r) == ["Here is a quick summary of the three changes,"], "\(texts(s, r))")
    r = TextChunker.scan(s, from: 0, to: s.length, engineIdle: false, config: cfg)
    check("no clause split while busy (short run)", texts(s, r).isEmpty, "\(texts(s, r))")

    s = "Done."
    r = TextChunker.idleFlush(s, from: 0, to: s.length, idle: 0.3, config: cfg)
    check("no flush before punctuation pause", r.chunks.isEmpty)
    r = TextChunker.idleFlush(s, from: 0, to: s.length, idle: 0.5, config: cfg)
    check("flush final sentence after short pause", texts(s, r) == ["Done."])

    s = "Thanks for waiting so patiently"
    r = TextChunker.idleFlush(s, from: 0, to: s.length, idle: 1.5, config: cfg)
    check("mid-sentence pause speaks whole words only", texts(s, r) == ["Thanks for waiting so"], "\(texts(s, r))")
    r = TextChunker.idleFlush(s, from: 0, to: s.length, idle: 2.7, config: cfg)
    check("long pause speaks everything", texts(s, r) == ["Thanks for waiting so patiently"], "\(texts(s, r))")
}

// MARK: SpeechText
do {
    check("heading", SpeechText.speakable("## Summary") == "Summary.")
    check("bullet + bold + code", SpeechText.speakable("- **Build** is `fixed`") == "Build is fixed", SpeechText.speakable("- **Build** is `fixed`") ?? "nil")
    let link = SpeechText.speakable("See [the docs](https://x.y/z) or https://www.example.com/path.")
    check("links", link == "See the docs or a link to example.com.", link ?? "nil")
    check("rule skipped", SpeechText.speakable("---") == nil)
    check("table row", SpeechText.speakable("| a | b |") == "a, b.")
    check("snake_case kept", SpeechText.speakable("Use snake_case names.") == "Use snake_case names.")
    check("language: pt", LanguageGuess.guess("Olá, este é um teste de voz em português.", previous: .english) == .portuguese)
    check("language: en", LanguageGuess.guess("This is a live speech test of the companion.", previous: .portuguese) == .english)
}

// MARK: Streaming
do {
    let (_, e, d) = makeWorld()
    let doc = d[0]
    doc.type("Hello, friend. ")
    check("first sentence starts while typing continues", e.started == ["Hello, friend."], "\(e.started)")
    doc.type("This is a live speech test.")
    doc.pause(0.5)
    e.finishAll()
    check("second sentence after pause, in order", e.started == ["Hello, friend.", "This is a live speech test."], "\(e.started)")
}

// MARK: Edit of queued (not yet heard) text
do {
    let (_, e, d) = makeWorld()
    let doc = d[0]
    doc.type("First sentence is speaking now. Second has a tpyo. ")
    check("second queued while first speaks", e.started.count == 1 && doc.tracker.queuedCount == 1)
    doc.backspace(6)
    doc.type("typo. ")
    e.finishAll()
    check("corrected text is spoken, typo never", e.started == ["First sentence is speaking now.", "Second has a typo."], "\(e.started)")
}

// MARK: Edit of already-spoken text
do {
    let (_, e, d) = makeWorld()
    let doc = d[0]
    doc.type("Alpha is spoken. ")
    e.finishAll()
    doc.replace(NSRange(location: 0, length: 5), with: "Gamma")
    doc.pause(3)
    check("editing spoken text does not repeat it", e.started == ["Alpha is spoken."], "\(e.started)")
    doc.type("Beta follows. ")
    e.finishAll()
    check("new text after edit is spoken", e.started == ["Alpha is spoken.", "Beta follows."], "\(e.started)")
    doc.type("The answer is 42. ")
    e.finishAll()
    doc.backspace(4)
    doc.type("43. ")
    e.finishAll()
    check("correcting heard text speaks only the replacement", e.started.suffix(2) == ["The answer is 42.", "43."], "\(e.started)")
}

// MARK: Edit inside the speaking sentence keeps the queue intact
do {
    let (_, e, d) = makeWorld()
    let doc = d[0]
    doc.type("Alpha one is speaking. Beta two queued. ")
    doc.replace(NSRange(location: 6, length: 3), with: "1")
    e.finishAll()
    check("queued chunk after an edit in the speaking chunk is untouched", e.started == ["Alpha one is speaking.", "Beta two queued."], "\(e.started)")
}

// MARK: Deleting the sentence being spoken stops it
do {
    let (_, e, d) = makeWorld()
    let doc = d[0]
    doc.type("Remove me now. Keep this. ")
    doc.replace(NSRange(location: 0, length: 15), with: "")
    e.finishAll()
    check("deleting spoken text stops it; remaining text still spoken once", e.started == ["Remove me now.", "Keep this."] && e.stops >= 1, "\(e.started) stops=\(e.stops)")
}

// MARK: Clear
do {
    let (q, e, d) = makeWorld()
    let doc = d[0]
    doc.type("One is first. Two is queued. ")
    doc.clear()
    check("clear stops current and empties queue", e.stops == 1 && q.isIdle)
    doc.type("Fresh start. ")
    e.finishAll()
    check("after clear only new text is spoken", e.started == ["One is first.", "Fresh start."], "\(e.started)")
}

// MARK: Stop
do {
    let (_, e, d) = makeWorld()
    let doc = d[0]
    doc.type("A one. B two. ")
    doc.tracker.stopReply()
    doc.type("C three. ")
    clockNow += 3.5
    doc.type("D four. ")
    e.finishAll()
    check("stop skips rest of reply, next reply after a pause speaks", e.started == ["A one.", "D four."] && e.stops == 1, "\(e.started)")
}

// MARK: Mute
do {
    let (q, e, d) = makeWorld()
    let doc = d[0]
    doc.tracker.setMuted(true)
    doc.type("Muted words here. ")
    doc.tracker.setMuted(false)
    doc.type("Audible again. ")
    q.setMuted(true)
    doc.type("Global mute too. ")
    q.setMuted(false)
    doc.type("Back. ")
    e.finishAll()
    check("box and global mute skip without replay", e.started == ["Audible again.", "Back."], "\(e.started)")
}

// MARK: Two boxes
do {
    let (_, e, d) = makeWorld(boxes: 2)
    d[0].type("Box one first. ")
    d[1].type("Box two second. ")
    d[0].type("Box one third. ")
    d[0].clear()
    e.finishAll()
    check("boxes share one ordered queue; clearing one box keeps the other", e.started == ["Box one first.", "Box two second."], "\(e.started)")
}

// MARK: Pause / resume
do {
    let (q, e, d) = makeWorld()
    q.pause()
    d[0].type("Waits for resume. ")
    check("nothing starts while paused", e.started.isEmpty)
    q.resume()
    check("resume starts queued speech", e.started == ["Waits for resume."])
}

// MARK: Fallback
do {
    let a = FakeEngine("primary"), b = FakeEngine("backup")
    let q = SpeechQueue(engines: [a, b], log: EventLog())
    keepAlive.append(q)
    let t = ReplyTracker(boxID: 1, queue: q); t.languageMode = .english
    let doc = Doc(t)
    a.failNext = true
    doc.type("Falls back cleanly. ")
    check("failed engine falls back to next", a.started.isEmpty && b.started == ["Falls back cleanly."])
    a.supports = { $0.language == .english }
    t.languageMode = .portuguese
    b.finishAll()
    doc.type("Isto vai para a voz portuguesa. ")
    check("language routing picks an engine that supports it", b.started.last == "Isto vai para a voz portuguesa.", "\(b.started)")
}

// MARK: Pause mid-sentence then continue
do {
    let (_, e, d) = makeWorld()
    d[0].type("This sentence pauses in the middle and")
    d[0].pause(1.5)
    d[0].type(" then continues. ")
    e.finishAll()
    check("typing pause speaks whole words, continuation follows", e.started == ["This sentence pauses in the middle", "and then continues."], "\(e.started)")
}

print("\n\(passes) passed, \(failures) failed")
exit(failures == 0 ? 0 : 1)
