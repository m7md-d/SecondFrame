// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "SecondFrame",
    platforms: [.macOS(.v15)],
    targets: [
        // Thin Objective-C wrapper around the private CGVirtualDisplay API.
        .target(
            name: "CVirtualDisplay",
            path: "Sources/CVirtualDisplay",
            cSettings: [.unsafeFlags(["-fobjc-arc"])]
        ),
        .executableTarget(
            name: "SecondFrame",
            dependencies: ["CVirtualDisplay"],
            path: "Sources/SecondFrame",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("VideoToolbox"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("Network"),
                .linkedFramework("ApplicationServices"),
            ]
        ),
    ],
    swiftLanguageModes: [.v5]
)
