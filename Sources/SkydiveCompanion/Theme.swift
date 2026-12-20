import AppKit

/// Design tokens for the boxes: Apple-like (system materials, SF Pro, SF Symbols, semantic
/// colors, light and dark), with one Skydive cue: the status capsule is a dark "ink" label,
/// like the marker labels Skydive draws on screen.
///
/// Provisional: Skydive's exact palette hasn't been checked (no screenshot of it was
/// used), so the accent is the system accent and the ink is a neutral near-black.
enum Theme {
    // Sizes
    static let headerHeight: CGFloat = 44
    static let iconPointSize: CGFloat = 16          // was 13 (default NSButton symbol size)
    static let hitTarget: CGFloat = 30              // was 24 × 22
    static let buttonCorner: CGFloat = 8
    static let spacing: CGFloat = 4
    static let groupSpacing: CGFloat = 10
    static let minContentWidth: CGFloat = 380
    /// Below this width the voice button shows only its icon (the language is in its tooltip).
    static let compactHeaderWidth: CGFloat = 460
    static let textInset = NSSize(width: 16, height: 12)
    static let defaultFontSize: CGFloat = 18

    static func noteFrame(anchor: NSRect, contentHeight: CGFloat) -> NSRect {
        let height = max(160, contentHeight)
        return NSRect(x: anchor.minX, y: anchor.maxY - height, width: anchor.width, height: height)
    }

    // Clamp the actual window after the cascade offset, preserving its size.
    // If it is larger than the screen, keep the header and left edge reachable.
    static func noteOrigin(frame: NSRect, visible: NSRect) -> NSPoint {
        NSPoint(x: max(visible.minX, min(frame.minX, visible.maxX - frame.width)),
                y: min(visible.maxY - frame.height, max(frame.minY, visible.minY)))
    }

    // Colors
    static var accent: NSColor { .controlAccentColor }
    static let highlightAlpha: CGFloat = 0.22
    static var highlight: NSColor { accent.withAlphaComponent(highlightAlpha) }
    /// The ink capsule behind the status text.
    static let ink = NSColor(name: "SkydiveCompanionInk") { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(white: 0.92, alpha: 0.14) : NSColor(white: 0.10, alpha: 0.86)
    }
    static let onInk = NSColor(name: "SkydiveCompanionOnInk") { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(white: 0.96, alpha: 1) : .white
    }
    static var hover: NSColor { NSColor.labelColor.withAlphaComponent(0.08) }
    static var pressed: NSColor { NSColor.labelColor.withAlphaComponent(0.16) }

    // Status colors (dot in the ink capsule)
    enum Status {
        static var idle: NSColor { NSColor.systemGray }
        static var typing: NSColor { NSColor.systemGray }
        static var queued: NSColor { NSColor.systemBlue }
        static var speaking: NSColor { NSColor.systemGreen }
        static var paused: NSColor { NSColor.systemYellow }
        static var stopped: NSColor { NSColor.systemOrange }
        static var muted: NSColor { NSColor.systemRed }
        static var loading: NSColor { NSColor.systemPurple }
        static var note: NSColor { NSColor.systemTeal }
    }

    static func symbol(_ name: String, _ description: String, size: CGFloat = iconPointSize) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: description)?
            .withSymbolConfiguration(.init(pointSize: size, weight: .medium))
    }

    /// The background of a box: the system popover material (adapts to light/dark, stays
    /// vivid when the app is not active, which a floating box usually isn't).
    static func makeBackground() -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .popover
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
}
