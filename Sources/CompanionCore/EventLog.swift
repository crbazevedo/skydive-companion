import Foundation

/// Timestamped event log. Written as JSON lines when a path is given (used by the
/// self-test and for latency measurements); optionally kept in memory for assertions.
public final class EventLog {
    public static let shared = EventLog()

    public struct Event {
        public let t: Double
        public let kind: String
        public let fields: [String: Any]
        public func string(_ key: String) -> String? { fields[key] as? String }
        public func int(_ key: String) -> Int? { fields[key] as? Int }
    }

    public private(set) var events: [Event] = []
    public var keepInMemory = false
    public var echo = false
    /// Replace reply text with its length when writing (diagnostic logs in normal use).
    public var redactsText = false
    private var handle: FileHandle?
    public var isWriting: Bool { handle != nil }
    public let t0 = ProcessInfo.processInfo.systemUptime

    public init() {}

    /// Seconds since the log was created (monotonic).
    public var now: Double { ProcessInfo.processInfo.systemUptime - t0 }

    public func open(path: String) {
        FileManager.default.createFile(atPath: path, contents: nil)
        handle = FileHandle(forWritingAtPath: path)
    }

    public func close() {
        try? handle?.close()
        handle = nil
    }

    public func log(_ kind: String, _ fields: [String: Any] = [:]) {
        let t = now
        if keepInMemory { events.append(Event(t: t, kind: kind, fields: fields)) }
        guard handle != nil || echo else { return }
        var obj = fields
        if redactsText {
            for (k, v) in obj where k == "text" || k == "title" {
                if let s = v as? String { obj[k] = "<\(s.count) chars>" }
            }
        }
        obj["t"] = (t * 1000).rounded() / 1000
        obj["ev"] = kind
        guard JSONSerialization.isValidJSONObject(obj),
              let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]) else { return }
        handle?.write(data)
        handle?.write(Data([10]))
        if echo, let s = String(data: data, encoding: .utf8) { print(s) }
    }

    public var mark: Int { events.count }
    public func since(_ mark: Int) -> ArraySlice<Event> { events[min(mark, events.count)...] }
}
