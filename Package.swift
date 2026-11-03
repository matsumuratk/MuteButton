// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MuteButton",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "MuteButtonCore"),
        .executableTarget(name: "MuteButton", dependencies: ["MuteButtonCore"]),
        .executableTarget(name: "MuteButtonHost"),
        .testTarget(name: "MuteButtonCoreTests", dependencies: ["MuteButtonCore"]),
    ],
    swiftLanguageModes: [.v5]
)
