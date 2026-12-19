import AppKit
import AVFoundation
import CompanionCore

private func onMain(_ f: @escaping () -> Void) {
    if Thread.isMainThread { f() } else { DispatchQueue.main.async(execute: f) }
}

// MARK: - Native: AVSpeechSynthesizer (on-device system voices, incl. Siri "Voice 4" and Piper add-ons)

final class NativeSpeechEngine: NSObject, SpeechEngine, AVSpeechSynthesizerDelegate {
    let name = "macOS"
    weak var sink: SpeechEngineSink?
    private let synth = AVSpeechSynthesizer()
    private var currentID: Int?
    private var currentUtterance: AVSpeechUtterance?
    private var started = false
    private var watchdog: DispatchWorkItem?
    var rate: Float = AVSpeechUtteranceDefaultSpeechRate
    var volume: Float = 1
    var watchdogSeconds: TimeInterval = 3

    override init() {
        super.init()
        synth.delegate = self
    }

    func canSpeak(_ item: SpeechItem) -> Bool { true }
    func prepare(_ item: SpeechItem) {}
    func discard(itemID: Int) {}

    func speak(_ item: SpeechItem) {
        let u = AVSpeechUtterance(string: item.text)
        if let v = VoiceCatalog.voice(for: item.language) { u.voice = v }
        u.rate = min(max(rate, AVSpeechUtteranceMinimumSpeechRate), AVSpeechUtteranceMaximumSpeechRate)
        u.volume = volume
        currentID = item.id
        currentUtterance = u
        started = false
        synth.speak(u)
        armWatchdog(for: u, id: item.id)
    }

    /// If audio never starts (voice broken/unavailable), report failure so the queue
    /// falls back to the next engine instead of hanging.
    private func armWatchdog(for u: AVSpeechUtterance, id: Int) {
        watchdog?.cancel()
        let wd = DispatchWorkItem { [weak self] in
            guard let self, self.currentUtterance === u, !self.started else { return }
            if self.synth.isPaused { self.armWatchdog(for: u, id: id); return }
            self.currentID = nil
            self.currentUtterance = nil
            self.synth.stopSpeaking(at: .immediate)
            self.sink?.engineDidFail(self, itemID: id, reason: "no audio start within \(self.watchdogSeconds)s")
        }
        watchdog = wd
        DispatchQueue.main.asyncAfter(deadline: .now() + watchdogSeconds, execute: wd)
    }

    func stop() {
        watchdog?.cancel()
        currentID = nil
        currentUtterance = nil
        if synth.isSpeaking || synth.isPaused { synth.stopSpeaking(at: .immediate) }
    }

    func pause() { if synth.isSpeaking { synth.pauseSpeaking(at: .immediate) } }
    func resume() { if synth.isPaused { synth.continueSpeaking() } }

    func speechSynthesizer(_ s: AVSpeechSynthesizer, didStart u: AVSpeechUtterance) {
        onMain {
            guard u === self.currentUtterance, let id = self.currentID else { return }
            self.started = true
            self.watchdog?.cancel()
            self.sink?.engineDidStart(self, itemID: id)
        }
    }

    func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        onMain {
            guard u === self.currentUtterance, let id = self.currentID else { return }
            self.currentID = nil
            self.currentUtterance = nil
            self.sink?.engineDidFinish(self, itemID: id)
        }
    }
}

// MARK: - Legacy native fallback: NSSpeechSynthesizer

final class LegacySpeechEngine: NSObject, SpeechEngine, NSSpeechSynthesizerDelegate {
    let name = "macOS legacy"
    weak var sink: SpeechEngineSink?
    private let synth = NSSpeechSynthesizer()
    private var currentID: Int?
    private lazy var voiceByLang: [SpeechLanguage: NSSpeechSynthesizer.VoiceName] = {
        var m: [SpeechLanguage: NSSpeechSynthesizer.VoiceName] = [:]
        for v in NSSpeechSynthesizer.availableVoices {
            let loc = NSSpeechSynthesizer.attributes(forVoice: v)[.localeIdentifier] as? String ?? ""
            for l in SpeechLanguage.allCases where m[l] == nil && loc.hasPrefix(l.rawValue) { m[l] = v }
        }
        return m
    }()
    var rateMultiplier: Float = 1
    var volume: Float = 1

    override init() {
        super.init()
        synth.delegate = self
    }

    func canSpeak(_ item: SpeechItem) -> Bool { true }
    func prepare(_ item: SpeechItem) {}
    func discard(itemID: Int) {}

    func speak(_ item: SpeechItem) {
        if let v = voiceByLang[item.language] { synth.setVoice(v) }
        synth.volume = volume
        synth.rate = 185 * rateMultiplier
        currentID = item.id
        if synth.startSpeaking(item.text) {
            sink?.engineDidStart(self, itemID: item.id)
        } else {
            currentID = nil
            sink?.engineDidFail(self, itemID: item.id, reason: "startSpeaking returned false")
        }
    }

    func stop() { currentID = nil; synth.stopSpeaking() }
    func pause() { synth.pauseSpeaking(at: .immediateBoundary) }
    func resume() { synth.continueSpeaking() }

    func speechSynthesizer(_ sender: NSSpeechSynthesizer, didFinishSpeaking finishedSpeaking: Bool) {
        onMain {
            guard let id = self.currentID else { return }
            self.currentID = nil
            self.sink?.engineDidFinish(self, itemID: id)
        }
    }
}

// MARK: - Kokoro (local neural, English af_heart) via the existing Python environment

/// Runs Resources/kokoro_helper.py with the user's existing Kokoro venv. Offline only
/// (HF_HUB_OFFLINE=1): it uses the cached Kokoro-82M weights and af_heart voice and never
/// downloads. Synthesizes the next chunks ahead while the current one plays.
final class KokoroEngine: NSObject, SpeechEngine, AVAudioPlayerDelegate {
    enum State: Equatable { case off, starting, ready, failed(String) }

    let name = "Kokoro"
    weak var sink: SpeechEngineSink?
    private(set) var state: State = .off { didSet { onStateChange?() } }
    var onStateChange: (() -> Void)?
    let pythonPath: String
    let voice: String
    var speed: Double = 1
    var volume: Float = 1
    var maxWait: TimeInterval = 3
    private(set) var loadMs: Int?

    private var process: Process?
    private var stdinHandle: FileHandle?
    private var lineBuffer = Data()
    private var inFlight = Set<Int>()
    private var discarded = Set<Int>()
    private var readyAudio: [Int: URL] = [:]
    private var waitingID: Int?
    private var waitDeadline: DispatchWorkItem?
    private var player: AVAudioPlayer?
    private var playingID: Int?
    private var playingURL: URL?
    private var paused = false
    private let outDir: URL
    private let log: EventLog

    init(pythonPath: String, voice: String, log: EventLog) {
        self.pythonPath = pythonPath
        self.voice = voice
        self.log = log
        outDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SkydiveCompanion-kokoro-\(getpid())", isDirectory: true)
        super.init()
    }

    var statusText: String {
        switch state {
        case .off: return "off"
        case .starting: return "starting…"
        case .ready: return "ready"
        case .failed(let why): return "unavailable (\(why))"
        }
    }

    func start() {
        switch state {
        case .starting, .ready: return
        default: break
        }
        guard let script = Bundle.main.url(forResource: "kokoro_helper", withExtension: "py") else {
            state = .failed("helper script missing from app bundle"); return
        }
        guard FileManager.default.isExecutableFile(atPath: pythonPath) else {
            state = .failed("python not found at \(pythonPath)"); return
        }
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: pythonPath)
        p.arguments = ["-I", "-u", script.path, outDir.path, voice]
        var env = ProcessInfo.processInfo.environment
        env["HF_HUB_OFFLINE"] = "1"
        env["TRANSFORMERS_OFFLINE"] = "1"
        env["HF_HUB_DISABLE_TELEMETRY"] = "1"
        env["PIP_NO_INDEX"] = "1"
        env["TOKENIZERS_PARALLELISM"] = "false"
        p.environment = env
        let inPipe = Pipe(), outPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        let errPath = outDir.appendingPathComponent("helper-stderr.log").path
        FileManager.default.createFile(atPath: errPath, contents: nil)
        p.standardError = FileHandle(forWritingAtPath: errPath) ?? FileHandle.nullDevice
        outPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil; return }
            DispatchQueue.main.async { self?.consume(data) }
        }
        p.terminationHandler = { [weak self] proc in
            let status = proc.terminationStatus
            DispatchQueue.main.async { self?.helperExited(status: status) }
        }
        do { try p.run() } catch {
            state = .failed("launch failed: \(error.localizedDescription)"); return
        }
        process = p
        stdinHandle = inPipe.fileHandleForWriting
        state = .starting
        log.log("kokoro-launch", ["python": pythonPath, "voice": voice])
    }

    func shutdown() {
        send(["op": "quit"])
        let p = process
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { if p?.isRunning == true { p?.terminate() } }
        process = nil
        player?.stop()
        try? FileManager.default.removeItem(at: outDir)
        state = .off
    }

    private func send(_ obj: [String: Any]) {
        guard let h = stdinHandle, let data = try? JSONSerialization.data(withJSONObject: obj) else { return }
        do {
            try h.write(contentsOf: data + Data([10]))
        } catch {
            log.log("kokoro-write-failed", ["error": error.localizedDescription])
        }
    }

    private func consume(_ data: Data) {
        lineBuffer.append(data)
        while let nl = lineBuffer.firstIndex(of: 10) {
            let line = lineBuffer.subdata(in: lineBuffer.startIndex..<nl)
            lineBuffer.removeSubrange(lineBuffer.startIndex...nl)
            if let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] { handle(obj) }
        }
    }

    private func handle(_ obj: [String: Any]) {
        if let ev = obj["event"] as? String {
            if ev == "ready" {
                loadMs = obj["load_ms"] as? Int
                state = .ready
                log.log("kokoro-ready", ["load_ms": loadMs ?? -1])
            } else if ev == "error" {
                state = .failed(obj["error"] as? String ?? "helper error")
                log.log("kokoro-error", ["error": obj["error"] as? String ?? ""])
                failWaiting(reason: "kokoro error")
            }
            return
        }
        guard let id = obj["id"] as? Int else { return }
        inFlight.remove(id)
        let ok = obj["ok"] as? Bool ?? false
        if ok, let path = obj["path"] as? String {
            let url = URL(fileURLWithPath: path)
            if discarded.remove(id) != nil { try? FileManager.default.removeItem(at: url); return }
            readyAudio[id] = url
            log.log("kokoro-audio", ["id": id, "synth_ms": obj["synth_ms"] as? Int ?? -1, "audio_ms": obj["audio_ms"] as? Int ?? -1])
            if waitingID == id && !paused {
                waitDeadline?.cancel()
                waitingID = nil
                play(id)
            }
        } else {
            discarded.remove(id)
            if waitingID == id { failWaiting(reason: obj["error"] as? String ?? "synthesis failed") }
        }
    }

    private func helperExited(status: Int32) {
        log.log("kokoro-exit", ["status": Int(status)])
        process = nil
        stdinHandle = nil
        inFlight.removeAll()
        if state != .off { state = .failed("helper exited (\(status))") }
        failWaiting(reason: "helper exited")
    }

    private func failWaiting(reason: String) {
        guard let id = waitingID else { return }
        waitingID = nil
        waitDeadline?.cancel()
        sink?.engineDidFail(self, itemID: id, reason: reason)
    }

    // MARK: SpeechEngine

    func canSpeak(_ item: SpeechItem) -> Bool { item.language == .english && state == .ready }

    private func request(_ item: SpeechItem) {
        inFlight.insert(item.id)
        send(["op": "synth", "id": item.id, "text": item.text, "speed": speed])
    }

    func prepare(_ item: SpeechItem) {
        guard state == .ready, item.language == .english, !inFlight.contains(item.id),
              readyAudio[item.id] == nil, inFlight.count < 2 else { return }
        request(item)
    }

    func discard(itemID: Int) {
        if inFlight.contains(itemID) {
            send(["op": "cancel", "id": itemID])
            discarded.insert(itemID)
        }
        if let url = readyAudio.removeValue(forKey: itemID) { try? FileManager.default.removeItem(at: url) }
    }

    func speak(_ item: SpeechItem) {
        guard state == .ready else {
            sink?.engineDidFail(self, itemID: item.id, reason: "kokoro \(statusText)"); return
        }
        if readyAudio[item.id] != nil && !paused { play(item.id); return }
        if readyAudio[item.id] == nil && !inFlight.contains(item.id) { request(item) }
        waitingID = item.id
        armDeadline(item.id)
    }

    /// If audio is not ready in time, fail so the queue uses the native voice for this chunk.
    private func armDeadline(_ id: Int) {
        waitDeadline?.cancel()
        let wd = DispatchWorkItem { [weak self] in
            guard let self, self.waitingID == id, !self.paused else { return }
            self.waitingID = nil
            self.discard(itemID: id)
            self.sink?.engineDidFail(self, itemID: id, reason: "kokoro audio not ready within \(self.maxWait)s")
        }
        waitDeadline = wd
        DispatchQueue.main.asyncAfter(deadline: .now() + maxWait, execute: wd)
    }

    private func play(_ id: Int) {
        guard let url = readyAudio.removeValue(forKey: id) else { return }
        do {
            let p = try AVAudioPlayer(contentsOf: url)
            p.delegate = self
            p.volume = volume
            p.prepareToPlay()
            player = p
            playingID = id
            playingURL = url
            guard p.play() else { throw NSError(domain: "Kokoro", code: 1, userInfo: [NSLocalizedDescriptionKey: "play() returned false"]) }
            sink?.engineDidStart(self, itemID: id)
        } catch {
            cleanupPlayer()
            sink?.engineDidFail(self, itemID: id, reason: "player: \(error.localizedDescription)")
        }
    }

    private func cleanupPlayer() {
        player = nil
        playingID = nil
        if let u = playingURL { try? FileManager.default.removeItem(at: u) }
        playingURL = nil
    }

    func stop() {
        waitDeadline?.cancel()
        if let w = waitingID { waitingID = nil; discard(itemID: w) }
        player?.stop()
        cleanupPlayer()
        paused = false
    }

    func pause() {
        paused = true
        player?.pause()
        waitDeadline?.cancel()
    }

    func resume() {
        paused = false
        if let p = player { p.play(); return }
        if let w = waitingID {
            if readyAudio[w] != nil { waitingID = nil; play(w) } else { armDeadline(w) }
        }
    }

    func audioPlayerDidFinishPlaying(_ p: AVAudioPlayer, successfully flag: Bool) {
        onMain {
            guard p === self.player, let id = self.playingID else { return }
            self.cleanupPlayer()
            self.sink?.engineDidFinish(self, itemID: id)
        }
    }
}
