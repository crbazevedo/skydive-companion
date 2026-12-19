// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "SkydiveCompanion",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "SkydiveCompanion", targets: ["SkydiveCompanion"]),
        .executable(name: "CompanionChecks", targets: ["CompanionChecks"]),
    ],
    targets: [
        // Pure logic: chunking, speech queue, edit tracking. No AppKit.
        .target(name: "CompanionCore", path: "Sources/CompanionCore"),
        // The macOS app (AppKit).
        .executableTarget(name: "SkydiveCompanion", dependencies: ["CompanionCore"], path: "Sources/SkydiveCompanion"),
        // Deterministic logic checks with a fake speech engine (no XCTest needed).
        .executableTarget(name: "CompanionChecks", dependencies: ["CompanionCore"], path: "Sources/CompanionChecks"),
    ]
)
