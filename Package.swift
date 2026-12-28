// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Pulsee",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "Pulsee", targets: ["Pulsee"])
    ],
    dependencies: [
        .package(path: "Bridges")
    ],
    targets: [
        .executableTarget(
            name: "Pulsee",
            dependencies: [
                .product(name: "PulseeWhisperBridge", package: "Bridges"),
                .product(name: "PulseeLlamaBridge", package: "Bridges")
            ],
            path: "Pulsee",
            exclude: [
                "Resources/Info.plist",
                "Resources/Pulsee.entitlements",
                "Resources/AppIcon.icns",
                "Resources/AppIcon.png",
                "Resources/AppIcon.iconset",
                "Resources/Assets.xcassets"
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("Vision"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("EventKit"),
                .linkedFramework("IOKit"),
                .linkedFramework("Accelerate"),
                .linkedFramework("Metal"),
                .linkedFramework("MetalKit"),
                .linkedLibrary("sqlite3")
            ]
        ),
        .testTarget(
            name: "PulseeTests",
            dependencies: ["Pulsee"],
            path: "Tests/PulseeTests"
        )
    ]
)
