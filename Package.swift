// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AwakeAnyway",
    platforms: [.macOS(.v14)],
    targets: [
        // Decisions, agent detection, the sleep lease and the XPC contract. No AppKit, so all of it is testable.
        .target(name: "AwakeCore"),
        // The menu bar app.
        .executableTarget(name: "AwakeAnyway", dependencies: ["AwakeCore"]),
        // The root helper that flips one power setting.
        .executableTarget(name: "AwakeAnywayHelper", dependencies: ["AwakeCore"]),
        .testTarget(name: "AwakeCoreTests", dependencies: ["AwakeCore"]),
    ]
)
