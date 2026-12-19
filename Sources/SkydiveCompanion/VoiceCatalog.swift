import AVFoundation
import CompanionCore

/// Picks installed, on-device voices per language. Never downloads anything.
enum VoiceCatalog {
    private static var cache: [SpeechLanguage: [AVSpeechSynthesisVoice]] = [:]
    private static var chosen: [SpeechLanguage: AVSpeechSynthesisVoice] = [:]

    /// Neural voices seen by a command-line probe on this Mac but missing from speechVoices()
    /// inside the app in the first run. Asked for by identifier; skipped if the system says no.
    private static let extraIdentifiers = ["com.apple.siri.natural.Nora", "com.apple.ttsbundle.gryphon-neural_Nora_en-US_premium"]

    static func candidates(_ lang: SpeechLanguage) -> [AVSpeechSynthesisVoice] {
        if let c = cache[lang] { return c }
        var all = AVSpeechSynthesisVoice.speechVoices()
        for id in extraIdentifiers where !all.contains(where: { $0.identifier == id }) {
            if let v = AVSpeechSynthesisVoice(identifier: id) { all.append(v) }
        }
        let list = all
            .filter { $0.language.hasPrefix(lang.rawValue)
                && !$0.voiceTraits.contains(.isNoveltyVoice)
                && !$0.voiceTraits.contains(.isPersonalVoice) }
            .sorted { score($0, lang) > score($1, lang) }
        cache[lang] = list
        return list
    }

    /// Ranking: premium > enhanced > default; prefer en-US / pt-BR; prefer Siri neural voices
    /// for English and user-installed add-on voices (e.g. Piper "Faber") for Portuguese;
    /// avoid the Eloquence character voices.
    static func score(_ v: AVSpeechSynthesisVoice, _ lang: SpeechLanguage) -> Int {
        var s: Int
        switch v.quality {
        case .premium: s = 30
        case .enhanced: s = 20
        default: s = 10
        }
        if v.language == (lang == .english ? "en-US" : "pt-BR") { s += 3 }
        if v.identifier.contains("siri") { s += 2 }
        if !v.identifier.hasPrefix("com.apple.") { s += lang == .portuguese ? 6 : 1 }
        if v.identifier.contains("eloquence") { s -= 6 }
        if v.identifier.contains("super-compact") { s -= 1 }
        if v.name == "Samantha" || v.name == "Luciana" { s += 1 }
        return s
    }

    static func voice(for lang: SpeechLanguage) -> AVSpeechSynthesisVoice? {
        if let v = chosen[lang] { return v }
        var v: AVSpeechSynthesisVoice?
        if let id = Pref.d.string(forKey: "voice.\(lang.rawValue)") { v = AVSpeechSynthesisVoice(identifier: id) }
        v = v ?? candidates(lang).first ?? AVSpeechSynthesisVoice(language: lang == .english ? "en-US" : "pt-BR")
        chosen[lang] = v
        return v
    }

    /// Forget cached lists when macOS adds or removes voices (e.g. a voice finished installing).
    static func startObserving(_ onChange: @escaping () -> Void) {
        NotificationCenter.default.addObserver(forName: AVSpeechSynthesizer.availableVoicesDidChangeNotification,
                                               object: nil, queue: .main) { _ in
            cache = [:]
            chosen = [:]
            onChange()
        }
    }

    static func setVoice(_ id: String, for lang: SpeechLanguage) {
        Pref.d.set(id, forKey: "voice.\(lang.rawValue)")
        chosen[lang] = nil
    }

    static func label(_ v: AVSpeechSynthesisVoice) -> String {
        let q: String
        switch v.quality {
        case .premium: q = "premium"
        case .enhanced: q = "enhanced"
        default: q = "standard"
        }
        let addOn = v.identifier.hasPrefix("com.apple.") ? "" : ", add-on"
        return "\(v.name) — \(v.language), \(q)\(addOn)"
    }
}

/// Kokoro voices already in the local Hugging Face cache. Only these can be offered: any other
/// Kokoro voice would need a download, which this app never does.
enum KokoroVoices {
    static func cached() -> [String] {
        let fm = FileManager.default
        let snapshots = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent(".cache/huggingface/hub/models--hexgrad--Kokoro-82M/snapshots")
        var names = Set<String>()
        for snap in (try? fm.contentsOfDirectory(atPath: snapshots.path)) ?? [] {
            let dir = snapshots.appendingPathComponent(snap).appendingPathComponent("voices")
            for f in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where f.hasSuffix(".pt") {
                let name = String(f.dropLast(3))
                // The helper runs Kokoro's American-English pipeline, so only a*_ voices fit.
                if name.hasPrefix("af_") || name.hasPrefix("am_") { names.insert(name) }
            }
        }
        return names.sorted()
    }
}
