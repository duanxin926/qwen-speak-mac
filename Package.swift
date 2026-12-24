// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "QwenSpeak",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "QwenSpeakCore", targets: ["QwenSpeakCore"]),
        .executable(name: "QwenSpeak", targets: ["QwenSpeak"])
    ],
    targets: [
        .target(
            name: "QwenSpeakCore",
            path: "Sources/QwenSpeakCore"
        ),
        .executableTarget(
            name: "QwenSpeak",
            dependencies: ["QwenSpeakCore"],
            path: "Sources/QwenSpeak",
            linkerSettings: [
                .linkedFramework("Carbon"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .executableTarget(
            name: "QwenSpeakCoreSelfTest",
            dependencies: ["QwenSpeakCore"],
            path: "Sources/QwenSpeakCoreSelfTest"
        ),
        .testTarget(
            name: "QwenSpeakCoreTests",
            dependencies: ["QwenSpeakCore"],
            path: "Tests/QwenSpeakCoreTests"
        )
    ]
)
