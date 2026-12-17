// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MacMirror",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "MacMirror", targets: ["MacMirror"])
    ],
    targets: [
        .executableTarget(
            name: "MacMirror",
            resources: [
                .process("Resources")
            ],
            linkerSettings: [
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("Network"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreImage"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("IOKit")
            ]
        )
    ]
)
