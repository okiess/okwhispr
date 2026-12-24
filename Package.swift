// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OkWhispr",
    // MLX (the local Cohere Transcribe 2B engine) requires macOS 15+.
    platforms: [.macOS(.v15)],
    dependencies: [
        // On-device speech recognition engine: Cohere Transcribe 2B via MLX.
        // Pinned to a tested revision: the branch can change at any time.
        .package(url: "https://github.com/soniqo/speech-swift", revision: "468db5f29e1304a140e3b8d9bb9ec8f2162c13bc"),
        // Already used by speech-swift. Needed to release the memory of a model.
        .package(url: "https://github.com/ml-explore/mlx-swift", from: "0.31.0"),
    ],
    targets: [
        .executableTarget(
            name: "OkWhispr",
            dependencies: [
                .product(name: "CohereTranscribeASR", package: "speech-swift"),
                .product(name: "MLX", package: "mlx-swift"),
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
