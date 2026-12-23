// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TravelMug",
    platforms: [.macOS(.v14)],
    targets: [
        // Decisions, agent detection, the sleep lease and the XPC contract. No AppKit, so all of it is testable.
        .target(name: "MugCore"),
        // The menu bar app.
        .executableTarget(name: "TravelMug", dependencies: ["MugCore"]),
        // The root helper that flips one power setting.
        .executableTarget(name: "TravelMugHelper", dependencies: ["MugCore"]),
        .testTarget(name: "MugCoreTests", dependencies: ["MugCore"]),
    ]
)
