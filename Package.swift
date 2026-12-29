// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SayChord",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(url: "https://github.com/TypeWhisper/mlx-audio-swift.git", revision: "2f019d8ec7b603dcff0257a879322a64e60576a0"),
        .package(url: "https://github.com/ml-explore/mlx-swift.git", exact: "0.31.6"),
        .package(url: "https://github.com/huggingface/swift-huggingface.git", exact: "0.10.1"),
        .package(url: "https://github.com/huggingface/swift-jinja.git", exact: "2.5.0"),
    ],
    targets: [
        .target(name: "CShim"),
        // The only target that links MLX. Everything else talks to it through QwenEngine.
        .target(
            name: "QwenASR",
            dependencies: [
                .product(name: "MLX", package: "mlx-swift"),
                .product(name: "MLXAudioCore", package: "mlx-audio-swift"),
                .product(name: "MLXAudioSTT", package: "mlx-audio-swift"),
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "Lite",
            dependencies: ["CShim", "QwenASR"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "LiteTests",
            dependencies: ["Lite", "QwenASR"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
