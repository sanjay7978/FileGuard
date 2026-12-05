// swift-tools-version: 6.0
// FileGuard Phase 0 proof of concept. Disposable: not part of the app.
import PackageDescription

let package = Package(
    name: "fgpoc",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(name: "fgpoc", path: "Sources/fgpoc")
    ]
)
