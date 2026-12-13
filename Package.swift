// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DaisyShortcut",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "DaisyShortcut", targets: ["DaisyShortcut"])
    ],
    targets: [
        .executableTarget(
            name: "DaisyShortcut",
            path: "Sources/DaisyShortcut",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Carbon"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("IOKit"),
                .linkedFramework("ServiceManagement")
            ]
        )
    ]
)
