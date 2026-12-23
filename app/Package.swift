// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "WD19TBControlCenter",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(name: "WD19TBKit", targets: ["WD19TBKit"]),
        .executable(name: "WD19TBControlCenter", targets: ["WD19TBControlCenter"])
    ],
    targets: [
        .target(
            name: "CDDCBridge",
            path: "Sources/CDDCBridge",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreFoundation")
            ]
        ),
        .target(
            name: "WD19TBKit",
            dependencies: ["CDDCBridge"],
            path: "Sources/WD19TBKit",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreFoundation"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("DiskArbitration"),
                .linkedFramework("SystemConfiguration")
            ]
        ),
        .executableTarget(
            name: "WD19TBControlCenter",
            dependencies: ["WD19TBKit"],
            path: "Sources/WD19TBControlCenter",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Charts")
            ]
        ),
        .testTarget(
            name: "WD19TBKitTests",
            dependencies: ["WD19TBKit"],
            path: "Tests/WD19TBKitTests"
        )
    ]
)
