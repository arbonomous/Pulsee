// swift-tools-version: 5.10
import PackageDescription

// Isolates whisper.xcframework and llama.xcframework into separate Swift modules
// because both XCFrameworks export ggml.h / ggml-backend.h / gguf.h in their
// Clang modulemaps and cannot be imported directly into the same Swift target.
let package = Package(
    name: "PulseeBridges",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(
            name: "PulseeWhisperBridge",
            targets: ["PulseeWhisperBridge"]
        ),
        .library(
            name: "PulseeLlamaBridge",
            targets: ["PulseeLlamaBridge"]
        )
    ],
    targets: [
        .binaryTarget(
            name: "whisper",
            url: "https://github.com/ggml-org/whisper.cpp/releases/download/b5907/whisper-b5907-xcframework.zip",
            checksum: "2482ad38f3c8f25a0521d284c9ad3e5838aaa812f57c936f32624b9b7b1bc36c"
        ),
        .binaryTarget(
            name: "llama",
            url: "https://github.com/ggml-org/llama.cpp/releases/download/b13721/llama-b13721-xcframework.zip",
            checksum: "3028175c92adbabddf5838077d7ae15b2b970dbab0a6e6fc2aead3c74c92a4cf"
        ),
        .target(
            name: "PulseeWhisperBridge",
            dependencies: ["whisper"],
            path: "PulseeWhisperBridge",
            linkerSettings: [
                .linkedFramework("Foundation"),
                .linkedFramework("Accelerate"),
                .linkedFramework("Metal"),
                .linkedFramework("MetalKit"),
                .linkedFramework("CoreML"),
                .linkedLibrary("c++")
            ]
        ),
        .target(
            name: "PulseeLlamaBridge",
            dependencies: ["llama"],
            path: "PulseeLlamaBridge",
            linkerSettings: [
                .linkedFramework("Foundation"),
                .linkedFramework("Accelerate"),
                .linkedFramework("Metal"),
                .linkedFramework("MetalKit"),
                .linkedLibrary("c++")
            ]
        )
    ]
)
