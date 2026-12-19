import Foundation

/// Earlier replies of a box, kept in memory only (newest first), so starting a new reply or
/// clearing never loses text by accident.
public struct ReplyHistory {
    public struct Entry: Equatable {
        public let text: String
        public let date: Date
    }

    public private(set) var entries: [Entry] = []
    public var limit = 30

    public init() {}

    /// Keeps `text` unless it is blank or the same as the newest entry. Returns true if kept.
    @discardableResult
    public mutating func archive(_ text: String, date: Date = Date()) -> Bool {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, entries.first?.text != text else { return false }
        entries.insert(Entry(text: text, date: date), at: 0)
        if entries.count > limit { entries.removeLast(entries.count - limit) }
        return true
    }

    /// A one-line menu title: the first line with words, without Markdown markers.
    public static func title(_ text: String, maxLength: Int = 48) -> String {
        let line = text.split(whereSeparator: \.isNewline)
            .map { SpeechText.speakable(String($0)) ?? "" }
            .first { !$0.isEmpty } ?? ""
        return line.count > maxLength ? String(line.prefix(maxLength - 1)) + "…" : line
    }
}

/// When typing that resumes after a quiet period starts a new reply (opt-in setting).
public enum NewReplyPolicy {
    /// True when the box already holds text, the new typing is at its very end (not an edit
    /// inside the text), no input method is composing, and the box has been quiet for at
    /// least `threshold` seconds. `threshold` 0 means the setting is off.
    public static func startsNewReply(threshold: TimeInterval, secondsSinceEdit: TimeInterval,
                                      textLength: Int, insertionAt: Int, composing: Bool) -> Bool {
        threshold > 0 && textLength > 0 && !composing && insertionAt >= textLength && secondsSinceEdit >= threshold
    }
}
