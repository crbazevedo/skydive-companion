// Headless check of the app's real main menu (built by AppDelegate.buildMainMenu) and of the
// focus-return logic. Nothing is shown on screen and no other app is activated: the activation
// itself is replaced by a recorder. Run by scripts/menucheck.sh.
import AppKit
import CompanionCore

NSApplication.shared.setActivationPolicy(.prohibited)
var failures = 0
func check(_ name: String, _ ok: Bool, _ detail: String = "") {
    print((ok ? "PASS  " : "FAIL  ") + name + (detail.isEmpty ? "" : "  [" + detail + "]"))
    if !ok { failures += 1 }
}

Pref.register()
let app = AppDelegate()
NSApp.delegate = app
app.setUpSpeechQueue()
var activated: [String] = []
app.focus.activator = { a in activated.append(a.localizedName ?? "?"); return true }
app.buildMainMenu()
let menu = NSApp.mainMenu!

let me = ProcessInfo.processInfo.processIdentifier
let other = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first
    ?? NSWorkspace.shared.runningApplications.first { $0.processIdentifier != me && $0.activationPolicy == .regular }!
app.focus.noteActivation(of: other)

// MARK: Shortcut mapping, through AppKit's own key-equivalent matching

func keyEvent(_ chars: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags) -> NSEvent {
    NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                     context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
}
let returnKey = "\r", enter = String(UnicodeScalar(UInt8(NSEnterCharacter)))
let cases: [(String, NSEvent, Bool)] = [
    ("⌥⌘ Return", keyEvent(returnKey, 36, [.command, .option]), true),
    ("⌥⌘ keypad Enter", keyEvent(enter, 76, [.command, .option, .numericPad]), true),
    ("⌥⌘ fn-Return (Enter)", keyEvent(enter, 76, [.command, .option, .function]), true),
    ("⌘ Return (Speak Pending Text Now, not return)", keyEvent(returnKey, 36, [.command]), false),
    ("⌥ Return alone", keyEvent(returnKey, 36, [.option]), false),
]
for (name, ev, shouldReturn) in cases {
    let before = activated.count
    _ = menu.performKeyEquivalent(with: ev)
    let fired = activated.count > before
    check("\(name) \(shouldReturn ? "returns" : "does not return") to the previous app", fired == shouldReturn,
          fired ? "activated \(activated.last!)" : "no activation")
}

// Which visible item owns ⌥⌘↩ and ⌘↩, as the menu shows them.
func allItems(_ m: NSMenu) -> [NSMenuItem] { m.items.flatMap { [$0] + ($0.submenu.map(allItems) ?? []) } }
let items = allItems(menu)
let mask: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
func owner(_ key: String, _ mods: NSEvent.ModifierFlags) -> [NSMenuItem] {
    items.filter { $0.keyEquivalent == key && $0.keyEquivalentModifierMask.intersection(mask) == mods }
}
let r = owner("\r", [.command, .option])
check("⌥⌘↩ is the visible item \"Finish Reply and Return to …\"",
      r.count == 1 && r[0].title.hasPrefix("Finish Reply and Return") && !r[0].isHidden,
      r.map { "\($0.title) hidden=\($0.isHidden)" }.joined(separator: "; "))
let f = owner("\r", [.command])
check("⌘↩ is \"Speak Pending Text Now\"", f.count == 1 && f[0].title == "Speak Pending Text Now", f.map(\.title).joined(separator: "; "))

// No two menu items share a shortcut.
var seen: [String: NSMenuItem] = [:]
var clashes: [String] = []
for i in items where !i.keyEquivalent.isEmpty {
    let mods = i.keyEquivalentModifierMask.intersection(mask)
    let k = "\(i.keyEquivalent.lowercased())|\(mods.rawValue)|\(i.keyEquivalent != i.keyEquivalent.lowercased())"
    if let prev = seen[k], prev.action != i.action { clashes.append("\(prev.title) / \(i.title)") } else { seen[k] = i }
}
check("no two menu items share a shortcut", clashes.isEmpty, clashes.joined(separator: ", "))
let ret = items.first { $0.action == #selector(AppDelegate.returnToPreviousApp(_:)) && !$0.isHidden }!
check("the item is enabled and names the app to return to",
      app.validateMenuItem(ret) && ret.title == "Finish Reply and Return to \(other.localizedName ?? "")", ret.title)

// MARK: Focus-return logic

let f2 = FocusReturn()
check("no app recorded yet → says so instead of guessing", f2.returnFocus() == .noPreviousApp)
f2.noteActivation(of: NSRunningApplication.current)
check("the companion itself is never recorded as the previous app", f2.previous == nil)
f2.noteActivation(of: other)
f2.noteActivation(of: NSRunningApplication.current)
check("…and keeps it after the companion is activated again", f2.previous?.processIdentifier == other.processIdentifier)
f2.activator = { _ in false }
check("a refused activation is reported, not hidden", f2.returnFocus() == .refused)

// MARK: Older build still running

let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("buildinfo-\(me)")
try! Data("one".utf8).write(to: tmp)
let b = BuildInfo(executable: tmp)
check("same build on disk → no warning", b.newerBuildOnDisk == nil)
try! FileManager.default.removeItem(at: tmp)          // what scripts/build.sh does
try! Data("two".utf8).write(to: tmp)
check("rebuilt on disk while running → warning", b.newerBuildOnDisk != nil)
try? FileManager.default.removeItem(at: tmp)

check("Kokoro coverage requires both starts", SelfTest.usedKokoroForBothSentences(["Kokoro", "Kokoro"]))
for starts in [[], ["macOS", "macOS"], ["Kokoro", "macOS"], ["Kokoro"]] {
    check("missing or fallback speech cannot count as Kokoro: \(starts)",
          !SelfTest.usedKokoroForBothSentences(starts))
}

// Event sequences from the isolated pause and the interrupted full run.
let firstPart = [("start", 2), ("pause", 2), ("resume", 2), ("finish", 2), ("start", 3)]
func pauseResult(_ tail: [(String, Int)], began: Bool = true, drained: Bool = true) -> Bool {
    let log = EventLog()
    log.keepInMemory = true
    for (kind, id) in firstPart + tail { log.log(kind, ["id": id]) }
    return SelfTest.completedPause(log.events, began: began, drained: drained)
}
let done = [("finish", 3)]
check("pause requires two matching finishes", pauseResult(done))
check("interrupted second start is inconclusive", !pauseResult([("pause", 3)], drained: false))
check("a missing finish cannot pass", !pauseResult([]))
check("a duplicate finish cannot pass", !pauseResult([("finish", 2)]))
check("cancellation invalidates pause", !pauseResult([("cancel", 3)] + done))
check("a start timeout cannot pass", !pauseResult(done, began: false))
check("an idle timeout cannot pass", !pauseResult(done, drained: false))

print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
