// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Helios",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(name: "HeliosKit", targets: ["HeliosKit"]),
        .executable(name: "Helios", targets: ["HeliosApp"]),
        .executable(name: "HeliosSelfTest", targets: ["HeliosSelfTest"])
    ],
    targets: [
        .target(
            name: "CHeliosBridge",
            path: "Sources/CHeliosBridge",
            publicHeadersPath: "include",
            cSettings: [
                .unsafeFlags(["-fobjc-arc", "-Wno-deprecated-declarations"])
            ],
            linkerSettings: [
                .linkedFramework("Foundation"),
                .linkedFramework("AppKit"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("IOKit"),
                .linkedFramework("ColorSync"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox")
            ]
        ),
        .target(
            name: "HeliosKit",
            dependencies: ["CHeliosBridge"],
            path: "Sources/HeliosKit",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ],
            linkerSettings: [
                .linkedFramework("Foundation"),
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreImage"),
                .linkedFramework("ColorSync"),
                .linkedFramework("IOKit"),
                .linkedFramework("Metal"),
                .linkedFramework("MetalKit"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("Network"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("AVFAudio"),
                .linkedFramework("AppIntents"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .executableTarget(
            name: "HeliosApp",
            dependencies: ["HeliosKit", "CHeliosBridge"],
            path: "Sources/HeliosApp",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .executableTarget(
            name: "HeliosSelfTest",
            dependencies: ["HeliosKit", "CHeliosBridge"],
            path: "Sources/HeliosSelfTest",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        )
    ]
)
