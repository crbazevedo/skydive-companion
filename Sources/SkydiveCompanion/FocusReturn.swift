import AppKit

/// Remembers which app was in front before the companion and gives the keyboard back to it.
///
/// On macOS 14 and later, activation is cooperative. The companion must first *yield*
/// activation to the other app, then ask for it to be activated on its behalf
/// (`activate(from:options:)`). A bare `activate()` from another app may be ignored.
final class FocusReturn {
    enum Outcome: String {
        case requested          // the system accepted the request
        case refused            // the system declined it
        case noPreviousApp      // nothing recorded yet
        case previousAppQuit    // the recorded app has quit
    }

    private(set) var previous: NSRunningApplication?
    let ownPID: pid_t
    /// Performs the activation. Replaced in the headless check so nothing changes on screen.
    var activator: (NSRunningApplication) -> Bool = FocusReturn.systemActivate

    init(ownPID: pid_t = ProcessInfo.processInfo.processIdentifier) {
        self.ownPID = ownPID
    }

    /// Call for every app activation (NSWorkspace.didActivateApplicationNotification).
    func noteActivation(of app: NSRunningApplication) {
        guard app.processIdentifier != ownPID else { return }
        previous = app
    }

    func returnFocus() -> Outcome {
        guard let a = previous else { return .noPreviousApp }
        guard !a.isTerminated else { return .previousAppQuit }
        return activator(a) ? .requested : .refused
    }

    static func systemActivate(_ app: NSRunningApplication) -> Bool {
        if #available(macOS 14.0, *) {
            NSApp.yieldActivation(to: app)
            if app.activate(from: NSRunningApplication.current, options: []) { return true }
        }
        return app.activate(options: [])
    }
}

/// Which build of the app is running, and whether a newer one has replaced it on disk.
/// (`open` on an app that is already running only brings the running copy forward.)
struct BuildInfo {
    let executable: URL?
    let launchedInode: UInt64?
    let launchedDate: Date?

    init(executable: URL? = Bundle.main.executableURL) {
        self.executable = executable
        let a = executable.flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path) }
        launchedInode = (a?[.systemFileNumber] as? NSNumber)?.uint64Value
        launchedDate = a?[.modificationDate] as? Date
    }

    /// The build on disk now, if it is not the one running.
    var newerBuildOnDisk: Date? {
        guard let url = executable,
              let a = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        let inode = (a[.systemFileNumber] as? NSNumber)?.uint64Value
        let date = a[.modificationDate] as? Date
        guard inode != launchedInode || date != launchedDate else { return nil }
        return date ?? Date()
    }

    static func describe(_ d: Date?) -> String {
        guard let d else { return "unknown" }
        return DateFormatter.localizedString(from: d, dateStyle: .medium, timeStyle: .short)
    }
}
