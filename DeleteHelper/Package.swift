// swift-tools-version: 5.9
import PackageDescription

// Sami Delete Helper: a small, non-sandboxed Mac app that confirms the system's
// "Allow Sami to delete…" Photos sheet, and only that sheet, for a deletion Sami
// itself just requested. See README.md in this folder.
let package = Package(
    name: "SamiDeleteHelper",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "SamiDeleteHelper", targets: ["SamiDeleteHelper"]),
        .executable(name: "SamiDeleteQAHost", targets: ["SamiDeleteQAHost"]),
    ],
    targets: [
        // Pure decision logic: no AppKit, no Accessibility, fully unit-testable.
        .target(name: "DeleteGuard"),
        .executableTarget(name: "SamiDeleteHelper", dependencies: ["DeleteGuard"]),
        // QA-only stand-in for Sami: asks the helper to arm, then deletes N test photos.
        .executableTarget(name: "SamiDeleteQAHost", dependencies: ["DeleteGuard"]),
        .testTarget(name: "DeleteGuardTests", dependencies: ["DeleteGuard"]),
    ]
)
