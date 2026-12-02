// swift-tools-version: 6.0
import Foundation
import PackageDescription

let cltTestingPlugin = "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib"
let testSwiftSettings: [SwiftSetting] = FileManager.default.fileExists(atPath: cltTestingPlugin)
    ? [.unsafeFlags(["-load-plugin-library", cltTestingPlugin])]
    : []

let package = Package(
    name: "KeepClick",
    defaultLocalization: "ru",
    platforms: [
        .macOS("27.0")
    ],
    products: [
        .executable(name: "KeepClick", targets: ["KeepClick"])
    ],
    targets: [
        .executableTarget(
            name: "KeepClick",
            path: "KeepClick",
            exclude: [
                "Resources/Info.plist",
                "Resources/KeepClick.entitlements",
                "Resources/Assets.xcassets",
                "Resources/Localizable.xcstrings"
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("VideoToolbox"),
                .linkedFramework("ImageIO"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("UserNotifications"),
                .linkedFramework("UniformTypeIdentifiers")
            ]
        ),
        .testTarget(
            name: "KeepClickTests",
            dependencies: ["KeepClick"],
            path: "KeepClickTests",
            swiftSettings: testSwiftSettings
        ),
        .testTarget(
            name: "KeepClickUITests",
            dependencies: ["KeepClick"],
            path: "KeepClickUITests",
            swiftSettings: testSwiftSettings
        )
    ]
)
