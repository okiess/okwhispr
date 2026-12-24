// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OkWhispr",
    // MLX (the local Cohere Transcribe 2B engine) requires macOS 15+.
    platforms: [.macOS(.v15)],
    dependencies: [
        // On-device speech recognition engine: Cohere Transcribe 2B via MLX.
        .package(url: "https://github.com/soniqo/speech-swift", branch: "main"),
    ],
    targets: [
        .executableTarget(
            name: "OkWhispr",
            dependencies: [
                .product(name: "CohereTranscribeASR", package: "speech-swift"),
                "OkWhisprCore",
            ],
            // Keep lenient Swift 5 concurrency semantics so the AppKit / Carbon /
            // AVAudio code compiles without heavy strict-concurrency churn.
            swiftSettings: [
                .swiftLanguageMode(.v5),
            ],
        ),
        // Pure logic (no AppKit, audio hardware, or MLX), so it is unit-testable.
        .target(
            name: "OkWhisprCore",
            swiftSettings: [
                .swiftLanguageMode(.v5),
            ],
        ),
        .testTarget(
            name: "OkWhisprCoreTests",
            dependencies: ["OkWhisprCore"],
            swiftSettings: [
                .swiftLanguageMode(.v5),
            ],
        ),
    ],
)
