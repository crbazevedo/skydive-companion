import Foundation
import NaturalLanguage

/// Turns a chunk of typed (Markdown-ish) text into what should be spoken.
public enum SpeechText {
    public static func speakable(_ raw: String) -> String? {
        var parts: [String] = []
        for sub in raw.split(omittingEmptySubsequences: true, whereSeparator: { $0.isNewline }) {
            var line = String(sub).trimmingCharacters(in: .whitespaces)
            if line.isEmpty || isRule(line) || isTableSeparator(line) { continue }
            var addStop = false
            if line.hasPrefix("#") {
                let hashes = line.prefix(while: { $0 == "#" }).count
                let rest = line.dropFirst(hashes)
                if hashes <= 6 && (rest.isEmpty || rest.first == " ") {
                    line = rest.trimmingCharacters(in: .whitespaces)
                    addStop = true
                }
            }
            while line.hasPrefix(">") { line = String(line.dropFirst()).trimmingCharacters(in: .whitespaces) }
            for marker in ["- [ ] ", "- [x] ", "- [X] ", "* [ ] ", "* [x] ", "- ", "* ", "+ ", "• "] where line.hasPrefix(marker) {
                line = String(line.dropFirst(marker.count))
                break
            }
            if line.hasPrefix("|") && line.hasSuffix("|") && line.count > 2 {
                let cells = line.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                line = cells.joined(separator: ", ")
                addStop = true
            }
            line = inline(line).trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if addStop, let last = line.last, !".!?:;…".contains(last) { line += "." }
            parts.append(line)
        }
        let out = parts.joined(separator: " ")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        guard out.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) }) else { return nil }
        return out
    }

    static func isRule(_ l: String) -> Bool {
        let t = l.replacingOccurrences(of: " ", with: "")
        return t.count >= 3 && (Set(t) == ["-"] || Set(t) == ["*"] || Set(t) == ["_"])
    }

    static func isTableSeparator(_ l: String) -> Bool {
        l.contains("-") && l.contains("|") && l.allSatisfy { "|-: ".contains($0) }
    }

    static func inline(_ s: String) -> String {
        var t = s
        t = t.replacingOccurrences(of: "!\\[([^\\]]*)\\]\\([^)]*\\)", with: "$1", options: .regularExpression)
        t = t.replacingOccurrences(of: "\\[([^\\]]+)\\]\\([^)]*\\)", with: "$1", options: .regularExpression)
        t = replaceURLs(t)
        t = t.replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "")
            .replacingOccurrences(of: "~~", with: "")
            .replacingOccurrences(of: "`", with: "")
        t = t.replacingOccurrences(of: "(?<![\\w*])\\*(?=\\S)|(?<=\\S)\\*(?![\\w*])", with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: "(?<![\\w])_(?=\\S)|(?<=\\S)_(?![\\w])", with: "", options: .regularExpression)
        return t
    }

    /// Bare URLs are read as "a link to host" instead of character soup.
    static func replaceURLs(_ s: String) -> String {
        guard let re = try? NSRegularExpression(pattern: "https?://[^\\s<>()\\[\\]]+") else { return s }
        let ns = s as NSString
        var out = s as NSString
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)).reversed() {
            var urlString = ns.substring(with: m.range)
            var trailing = ""
            while let last = urlString.last, ".,;:!?".contains(last) {
                trailing = String(last) + trailing
                urlString.removeLast()
            }
            var host = URL(string: urlString)?.host ?? "a website"
            if host.hasPrefix("www.") { host.removeFirst(4) }
            out = out.replacingCharacters(in: m.range, with: "a link to \(host)\(trailing)") as NSString
        }
        return out as String
    }
}

public enum SpeechLanguage: String, CaseIterable {
    case english = "en", portuguese = "pt"
    public var displayName: String { self == .english ? "English" : "Português" }
}

public enum LanguageMode: String, CaseIterable {
    case auto, english, portuguese

    public var menuTitle: String {
        switch self {
        case .auto: return "Auto-detect English / Português"
        case .english: return "English only"
        case .portuguese: return "Português only"
        }
    }
}

/// On-device language guess (NaturalLanguage framework), restricted to English/Portuguese.
public enum LanguageGuess {
    public static func guess(_ text: String, previous: SpeechLanguage) -> SpeechLanguage {
        let letters = text.unicodeScalars.filter { CharacterSet.letters.contains($0) }.count
        if letters < 12 {
            // Too short for statistics; Portuguese-only letters are still a strong hint.
            return text.rangeOfCharacter(from: CharacterSet(charactersIn: "ãõçÃÕÇáâêíóôúÁÂÊÍÓÔÚ")) != nil ? .portuguese : previous
        }
        let r = NLLanguageRecognizer()
        r.languageConstraints = [.english, .portuguese]
        r.processString(text)
        let h = r.languageHypotheses(withMaximum: 2)
        if (h[.english] ?? 0) >= 0.7 { return .english }
        if (h[.portuguese] ?? 0) >= 0.7 { return .portuguese }
        return previous
    }
}
