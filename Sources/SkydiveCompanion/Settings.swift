import Foundation
import CompanionCore

/// User preferences (UserDefaults domain local.skydive.companion).
enum Pref {
    static let d = UserDefaults.standard

    static func register() {
        d.register(defaults: [
            "engine": "native",            // "native" | "kokoro"
            "rate": 1.0,                   // speed multiplier
            "volume": 1.0,
            "fontSize": 18.0,
            "keepOnTop": true,
            "allSpaces": false,
            "opacity": 1.0,
            "highlight": true,
            "fastStart": true,
            "speakDuringPauses": true,
            "idlePunctuation": 0.45,
            "idlePhrase": 1.4,
            "idleFinal": 2.6,
            "replyGap": 3.0,
            "defaultLanguage": "en",
            "languageMode": "auto",
            "autoNewReplyAfter": 0.0,      // seconds of quiet after which typing starts a new reply; 0 = off        // auto | english | portuguese (new boxes)
            "kokoroPython": NSHomeDirectory() + "/Documents/Skydive/kokoro-tts-test/bin/python3",
            "kokoroVoice": "af_heart",
            "kokoroMaxWait": 3.0,
        ])
    }

    static func string(_ k: String) -> String { d.string(forKey: k) ?? "" }
    static func double(_ k: String) -> Double { d.double(forKey: k) }
    static func bool(_ k: String) -> Bool { d.bool(forKey: k) }

    static func chunkerConfig() -> ChunkerConfig {
        var c = ChunkerConfig()
        c.fastStart = bool("fastStart")
        c.speakDuringPauses = bool("speakDuringPauses")
        c.idlePunctuation = double("idlePunctuation")
        c.idlePhrase = double("idlePhrase")
        c.idleFinal = double("idleFinal")
        return c
    }
}

/// Command-line options (used by the self-test; normal launches pass none).
struct LaunchOptions {
    var selftest: [String]?
    var logPath: String?
    var reportPath: String?
    var volume: Float?
    var engine: String?
    var noHotkeys = false

    init(arguments: [String]) {
        var it = arguments.dropFirst().makeIterator()
        while let a = it.next() {
            switch a {
            case "--selftest": selftest = (it.next() ?? "all").split(separator: ",").map(String.init)
            case "--log": logPath = it.next()
            case "--report": reportPath = it.next()
            case "--volume": volume = it.next().flatMap(Float.init)
            case "--engine": engine = it.next()
            case "--no-hotkeys": noHotkeys = true
            default: break
            }
        }
    }
}
