// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "VideoEditor",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "EditorCore"),
        // `scripts/build-app.sh` turns this into an app and adds the files in Resources.
        .executableTarget(name: "VideoEditor", dependencies: ["EditorCore"], exclude: ["Resources"]),
        .testTarget(name: "EditorCoreTests", dependencies: ["EditorCore", "VideoEditor"]),
    ]
)
