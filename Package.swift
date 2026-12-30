// swift-tools-version:6.1
import PackageDescription

let package = Package(
    name: "LocalFlow",
    platforms: [.macOS(.v14)],
    dependencies: [
        // No traits: skips the text-normalisation binary that only its TTS needs.
        .package(url: "https://github.com/FluidInference/FluidAudio.git", from: "0.17.7", traits: []),
    ],
    targets: [
        .executableTarget(
            name: "LocalFlow",
            dependencies: [.product(name: "FluidAudio", package: "FluidAudio")],
            path: "Sources/LocalFlow",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .testTarget(name: "LocalFlowTests", dependencies: ["LocalFlow"], path: "Tests/LocalFlowTests"),
    ],
    swiftLanguageModes: [.v5]
)
