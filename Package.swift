// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CodexSessions",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "CodexSessions", targets: ["CodexSessions"])],
    targets: [
        .target(name: "CodexSessionsCore"),
        .executableTarget(name: "CodexSessions", dependencies: ["CodexSessionsCore"]),
        .testTarget(name: "CodexSessionsCoreTests", dependencies: ["CodexSessionsCore"]),
        .testTarget(name: "CodexSessionsUITests", dependencies: ["CodexSessions"]),
    ],
    swiftLanguageModes: [.v5]
)
