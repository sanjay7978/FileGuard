// swift-tools-version: 6.0
// FileGuard — SwiftPM manifest (see docs/adr/0006-swiftpm-first-project.md).
import PackageDescription

let package = Package(
    name: "FileGuard",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "FileGuard", targets: ["FileGuard"]),
    ],
    targets: [
        // UI-free domain logic, services and infrastructure. Everything testable lives here.
        .target(
            name: "FileGuardCore",
            path: "FileGuard",
            exclude: ["App", "Features", "Resources"],
            sources: ["Core", "Services", "Shared"]
        ),
        // Thin SwiftUI/AppKit shell: lifecycle, composition, views.
        .executableTarget(
            name: "FileGuard",
            dependencies: ["FileGuardCore"],
            path: "FileGuard",
            exclude: ["Core", "Services", "Shared", "Resources"],   // Resources are used by scripts/build-app.sh
            sources: ["App", "Features"]
        ),
        // Deterministic unit tests (no real filesystem, no timing).
        .testTarget(
            name: "FileGuardTests",
            dependencies: ["FileGuardCore", "FileGuard"],
            path: "FileGuardTests"
        ),
        // Tests that touch the real filesystem — always inside disposable temp folders.
        .testTarget(
            name: "FileGuardIntegrationTests",
            dependencies: ["FileGuardCore", "FileGuard"],
            path: "FileGuardIntegrationTests"
        ),
    ]
)
