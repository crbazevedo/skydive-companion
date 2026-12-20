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
    var deferStart = false
    var current: SpeechItem?
    var started: [String] = []
    var stops = 0
    init(_ name: String) { self.name = name }
    func canSpeak(_ item: SpeechItem) -> Bool { supports(item) }
    var prepared = Set<Int>()
    func prepare(_ item: SpeechItem) { prepared.insert(item.id) }
    func discard(itemID: Int) {}
    func speak(_ item: SpeechItem) {
        if failNext { failNext = false; sink?.engineDidFail(self, itemID: item.id, reason: "test"); return }
        current = item
        if !deferStart { signalStart() }
    }
    func signalStart() {
        guard let item = current else { return }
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

// Reproduce both sides of the engine start callback without real-time sleeps.
for editBeforeStart in [true, false] {
    let (q, e, docs) = makeWorld()
    let doc = docs[0]
    let first = "First, this sentence keeps the voice busy for a few seconds while typing continues."
    e.deferStart = true
    doc.type(first + " Second has a tpyo. ", dt: 1.0 / 60)
    let original = q.current?.id
    check("during synthesis both sentences count as queued",
          q.current?.text == first && !q.currentStarted && doc.tracker.queuedCount == 2
          && q.pending.map(\.text) == ["Second has a tpyo."])
    e.deferStart = false
    if !editBeforeStart {
        e.signalStart()
        check("after start only the typo is queued", q.currentStarted && doc.tracker.queuedCount == 1
              && q.pending.map(\.text) == ["Second has a tpyo."])
    }
    doc.backspace(6)
    doc.type("typo. ", dt: 1.0 / 40)
    check("edit preserves first item and replaces only the typo (before start: \(editBeforeStart))",
          q.current?.id == original && e.stops == 0 && q.pending.map(\.text) == ["Second has a typo."])
    if editBeforeStart { e.signalStart() }
    e.finishAll()
    check("exact speech order (before start: \(editBeforeStart))",
          q.isIdle && e.started == [first, "Second has a typo."])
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

// MARK: Short chunks: language from words, context and the previous reply
do {
    check("short: 'Sim.' is Portuguese even after English", LanguageGuess.guess("Sim.", previous: .english) == .portuguese)
    check("short: 'Yes.' is English even after Portuguese", LanguageGuess.guess("Yes.", previous: .portuguese) == .english)
    check("short: ambiguous 'Ok.' follows the previous language", LanguageGuess.guess("Ok.", previous: .portuguese) == .portuguese)
    check("short: ambiguous 'Ok.' uses the text that follows",
          LanguageGuess.guess("Ok.", context: " Vou verificar o arquivo agora mesmo para você.", previous: .english) == .portuguese)
    check("short: 'Done.' is English", LanguageGuess.guess("Done.", previous: .portuguese) == .english)

    let (_, e, d) = makeWorld()
    var langs: [String] = []
    let probe = EventLog(); _ = probe
    d[0].tracker.languageMode = .auto
    d[0].type("Sim. ")
    d[0].type("Vou verificar isso agora mesmo para você. ")
    langs = d[0].tracker.segments.map { $0.item.language.rawValue }
    e.finishAll()
    check("reply 'Sim. Vou verificar…' is all Portuguese", langs == ["pt", "pt"], "\(langs)")
    d[0].clear()
    d[0].type("Ok. ")
    let afterClear = d[0].tracker.segments.first?.item.language
    e.finishAll()
    check("after a Portuguese reply, a new short 'Ok.' stays Portuguese", afterClear == .portuguese, "\(String(describing: afterClear))")
}

// MARK: One voice per reply (no switch when a voice finishes loading mid-reply)
do {
    let k = FakeEngine("Kokoro")
    let m = FakeEngine("macOS")
    var kokoroReady = false
    k.supports = { _ in kokoroReady }
    let log = EventLog()
    let q = SpeechQueue(engines: [k, m], log: log)
    keepAlive.append(q)
    let t = ReplyTracker(boxID: 1, queue: q)
    t.languageMode = .english
    let doc = Doc(t)
    doc.type("First sentence starts while Kokoro loads. Second sentence is already queued. ")
    kokoroReady = true
    m.finish()
    doc.type("Third arrives after Kokoro is ready. ")
    m.finishAll()
    check("a reply that started on the fallback voice keeps it to the end",
          k.started.isEmpty && m.started.count == 3, "Kokoro: \(k.started) macOS: \(m.started)")
    doc.clear()
    doc.type("A new reply uses Kokoro. ")
    check("the next reply uses the chosen voice", k.started == ["A new reply uses Kokoro."], "\(k.started)")
    k.finishAll()
    clockNow += 5
    kokoroReady = false
    doc.type("After a pause, a new reply may fall back again. ")
    check("new reply after a pause picks the voice afresh", m.started.last == "After a pause, a new reply may fall back again.", "\(m.started)")
    m.finishAll()
}

// MARK: Reply history and new-reply rule
do {
    var h = ReplyHistory()
    check("history ignores blank text", !h.archive("  \n ") && h.entries.isEmpty)
    h.archive("First reply.")
    h.archive("First reply.")
    h.archive("## Second\nbody")
    check("history keeps newest first, no duplicate in a row", h.entries.map(\.text) == ["## Second\nbody", "First reply."], "\(h.entries.map(\.text))")
    check("history title strips Markdown", ReplyHistory.title("## Second\nbody") == "Second.", ReplyHistory.title("## Second\nbody"))
    h.limit = 3
    for i in 0..<5 { h.archive("r\(i)") }
    check("history is capped", h.entries.count == 3 && h.entries.first?.text == "r4")

    check("new reply: off by default (threshold 0)", !NewReplyPolicy.startsNewReply(threshold: 0, secondsSinceEdit: 99, textLength: 10, insertionAt: 10, composing: false))
    check("new reply: typing at the end after the quiet period", NewReplyPolicy.startsNewReply(threshold: 10, secondsSinceEdit: 12, textLength: 10, insertionAt: 10, composing: false))
    check("new reply: not before the quiet period", !NewReplyPolicy.startsNewReply(threshold: 10, secondsSinceEdit: 4, textLength: 10, insertionAt: 10, composing: false))
    check("new reply: not for an edit inside the text", !NewReplyPolicy.startsNewReply(threshold: 10, secondsSinceEdit: 60, textLength: 10, insertionAt: 3, composing: false))
    check("new reply: not while an input method is composing", !NewReplyPolicy.startsNewReply(threshold: 10, secondsSinceEdit: 60, textLength: 10, insertionAt: 10, composing: true))
    check("new reply: not in an empty box", !NewReplyPolicy.startsNewReply(threshold: 10, secondsSinceEdit: 60, textLength: 0, insertionAt: 0, composing: false))
}

// MARK: Pause: a new reply wins
do {
    // New reply in another box while paused.
    let (q, e, d) = makeWorld(boxes: 2)
    d[0].type("Old reply first sentence. Old reply second sentence. ")
    q.pause()
    let oldText = d[0].s as String
    d[1].type("New reply in box two. ")
    check("paused + new reply in another box: old reply's audio is dropped",
          q.current == nil && q.pending.map(\.text) == ["New reply in box two."] && e.stops >= 1, "\(q.pending.map(\.text))")
    check("…old reply's text and box stay", d[0].s as String == oldText && d[0].tracker.segments.isEmpty)
    check("…new reply waits for Resume", q.paused && e.current == nil)
    q.resume(); e.finishAll()
    check("…after Resume only the new reply is spoken",
          e.started == ["Old reply first sentence.", "New reply in box two."], "\(e.started)") // first was already audible before Pause
}
do {
    // Same box, new reply typed below after a pause, while paused.
    let (q, e, d) = makeWorld(boxes: 1)
    d[0].type("Old reply first sentence. Old reply second sentence. ")
    q.pause(); d[0].pause(4)
    d[0].type("\nNew reply typed below. ")
    q.resume(); e.finishAll()
    check("paused + new reply typed below in the same box: only the new reply follows",
          e.started == ["Old reply first sentence.", "New reply typed below."], "\(e.started)")
}
do {
    // Same reply continuing while paused (no typing pause): nothing is dropped.
    let (q, e, d) = makeWorld(boxes: 1)
    d[0].type("First sentence. ")
    q.pause()
    d[0].type("Second sentence of the same reply. ")
    q.resume(); e.finishAll()
    check("paused + the same reply keeps arriving: nothing dropped",
          e.started == ["First sentence.", "Second sentence of the same reply."], "\(e.started)")
}
do {
    // Not paused: replies in two boxes keep their order (unchanged).
    let (_, e, d) = makeWorld(boxes: 2)
    d[0].type("Box one speaks first. Box one again. ")
    d[1].type("Box two waits. ")
    e.finishAll()
    check("not paused: boxes keep commit order (unchanged)",
          e.started == ["Box one speaks first.", "Box one again.", "Box two waits."], "\(e.started)")
}

// Delayed text must not be allowed to take priority back from a newer edit.
for old in ["Old sentence. unfinished tail", "unfinished tail"] {
    let (q, e, d) = makeWorld(boxes: 2)
    d[0].type(old)
    let heard = e.started
    q.pause()
    d[1].type("New. ")
    d[0].pause(3)
    q.resume()
    e.finishAll()
    check("old idle flush cannot replace new reply: \(old)",
          e.started == heard + ["New."] && d[0].s as String == old, "\(e.started)")
}
do {
    let (q, e, d) = makeWorld(boxes: 2)
    d[0].type("Old sentence. unfinished tail")
    q.pause()
    d[1].type("New")
    q.resume()
    check("resume before new punctuation never resumes old audio", q.isIdle && e.stops == 1)
    d[0].pause(3)
    d[1].tracker.idleTick()
    e.finishAll()
    check("only new pending text survives resume", e.started == ["Old sentence.", "New"], "\(e.started)")
}
do {
    let (q, e, d) = makeWorld()
    d[0].type("First sentence. Second tpyo. ")
    q.pause()
    d[0].pause(4)
    let firstID = q.current?.id
    d[0].replace(d[0].s.range(of: "tpyo"), with: "typo")
    check("editing a queued word after a pause keeps the paused sentence",
          firstID != nil && q.current?.id == firstID && e.stops == 0 && q.pending.map(\.text) == ["Second typo."])
    q.resume()
    e.finishAll()
    check("corrected sentence follows without restarting", e.started == ["First sentence.", "Second typo."])
}
do {
    let (q, e, _) = makeWorld()
    q.setMuted(true)
    q.enqueue(SpeechItem(id: q.makeID(), boxID: 1, text: "Late sample.", language: .english, owner: nil))
    q.setMuted(false)
    check("mute rejects late audio even after unmute", e.started.isEmpty && q.isIdle)
}

do {
    let (q, e, d) = makeWorld()
    d[0].type("Old sentence. unfinished tail")
    q.pause()
    clockNow += 4 // a delayed idle timer has not yet run
    d[0].type("New sentence. ")
    q.resume()
    e.finishAll()
    check("same-box reply after gap skips the old tail",
          e.started == ["Old sentence.", "New sentence."], "\(e.started)")
}
do {
    let (q, e, d) = makeWorld(boxes: 2)
    d[0].type("Keep speaking. ")
    q.pause()
    d[1].tracker.setMuted(true)
    d[1].type("Silent note. ")
    check("muted note cannot take priority", e.stops == 0 && q.current?.text == "Keep speaking.")
}
do {
    let (q, e, d) = makeWorld(boxes: 2)
    d[0].type("First. ")
    q.pause()
    d[1].type("Second")
    d[0].type("Third. ")
    d[1].pause(3)
    q.resume()
    e.finishAll()
    check("switching back to an earlier box suppresses the intervening tail",
          e.started == ["First.", "Third."], "\(e.started)")
}

// A sample waiting for Kokoro is cancellable before an engine starts.
for action in ["ready", "stop-all", "mute-all", "close", "replace", "failure", "other box"] {
    let (q, e, d) = makeWorld(boxes: 2)
    func sample(_ language: SpeechLanguage, _ text: String) -> SpeechItem {
        SpeechItem(id: q.makeID(), boxID: 1, text: text, language: language, owner: nil)
    }
    q.requestSample(sample(.english, "EN"), waitForEngine: true)
    check("sample waits during loading (\(action))", q.isIdle && e.started.isEmpty)
    var expected: [String] = []
    switch action {
    case "stop-all": q.cancelAll(reason: "stop-all")
    case "mute-all": q.setMuted(true); q.setMuted(false)
    case "close": d[0].tracker.reset(reason: "box-closed")
    case "replace":
        q.requestSample(sample(.portuguese, "PT"), waitForEngine: false)
        expected = ["PT"]
    case "failure": q.resolveSample(ready: false)
    case "other box":
        d[1].tracker.reset(reason: "box-closed")
        expected = ["EN"]
    default: expected = ["EN"]
    }
    q.resolveSample(ready: true)
    q.resolveSample(ready: true)
    e.finishAll()
    check("deferred sample: \(action)", e.started == expected && e.stops == 0, "\(e.started)")
}

// Retiring a voice must not start prepared audio on the player about to shut down.
do {
    let (q, old, docs) = makeWorld()
    let next = FakeEngine("replacement")
    q.engines = [old, next]
    q.lookahead = 1
    docs[0].type("First sentence. Prepared sentence. Last sentence. ")
    check("A speaking, only B prepared, C waiting",
          q.currentStarted && old.started == ["First sentence."] && q.pending.count == 2 &&
          old.prepared == [q.pending[0].id])
    q.retire(old)
    old.stop() // shutdown has no completion callback
    next.finishAll()
    check("retiring A routes B and C to replacement and drains queue",
          old.started == ["First sentence."] && next.started == ["Prepared sentence.", "Last sentence."] && q.isIdle,
          "old=\(old.started) next=\(next.started) current=\(q.current?.text ?? "-")")
}

for global in [false, true] {
    for paused in [false, true] {
        let (q, e, docs) = makeWorld(boxes: 2)
        let d = docs[0]
        func mute(_ value: Bool) {
            if global { q.setMuted(value) } else { d.tracker.setMuted(value) }
        }
        if paused { q.pause() }
        mute(true)
        d.type("informação privada")
        if global { docs[1].type("second private fragment") }
        mute(false)
        d.pause(3)
        docs[1].tracker.idleTick()
        if paused { q.resume() }
        e.finishAll()
        let label = "global=\(global) paused=\(paused)"
        check("no muted tail after unmute \(label)", q.isIdle && e.started.isEmpty,
              "started=\(e.started)")
        d.type(" Public sentence. ")
        e.finishAll()
        check("visible text survives and new speech works \(label)",
              d.s as String == "informação privada Public sentence. " &&
              (!global || docs[1].s as String == "second private fragment") &&
              e.started.last == "Public sentence.")
    }
}

// MARK: Diagnostic log redaction
do {
    let path = NSTemporaryDirectory() + "eventlog-redact-\(ProcessInfo.processInfo.processIdentifier).jsonl"
    let l = EventLog()
    l.redactsText = true
    l.open(path: path)
    l.log("speak", ["text": "Olá, amigo. Segredo do usuário.", "box": 1])
    l.close()
    let out = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
    try? FileManager.default.removeItem(atPath: path)
    check("diagnostic log keeps timings but not reply text", out.contains("\"<31 chars>\"") && !out.contains("Segredo") && out.contains("\"box\":1"), out)
}

print("\n\(passes) passed, \(failures) failed")
exit(failures == 0 ? 0 : 1)
