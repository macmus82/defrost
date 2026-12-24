// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Defrost",
    platforms: [.macOS(.v15)],
    targets: [
        // Pure logic: parsing, rules, safety policy. No UI, no side effects, fully testable.
        .target(name: "DefrostCore"),
        // The menu bar app: samplers, actions, interface.
        .executableTarget(name: "Defrost", dependencies: ["DefrostCore"]),
        .testTarget(name: "DefrostCoreTests", dependencies: ["DefrostCore"]),
    ],
    swiftLanguageModes: [.v5]
)
