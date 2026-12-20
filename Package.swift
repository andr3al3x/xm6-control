// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "XM6Control",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "XM6Protocol", targets: ["XM6Protocol"]),
        .library(name: "XM6AppCore", targets: ["XM6AppCore"]),
        .executable(name: "XM6Control", targets: ["XM6Control"]),
    ],
    targets: [
        .target(
            name: "XM6Protocol",
            path: "Sources/XM6Protocol"
        ),
        .target(
            name: "XM6AppCore",
            dependencies: ["XM6Protocol"],
            path: "Sources/XM6AppCore",
            linkerSettings: [
                .linkedFramework("IOBluetooth"),
                .linkedFramework("AppKit"),
                .linkedFramework("ServiceManagement"),
            ]
        ),
        .executableTarget(
            name: "XM6Control",
            dependencies: ["XM6Protocol", "XM6AppCore"],
            path: "Sources/XM6Control",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
            ]
        ),
        .testTarget(
            name: "XM6ProtocolTests",
            dependencies: ["XM6Protocol"],
            path: "Tests/XM6ProtocolTests"
        ),
        .testTarget(
            name: "XM6AppCoreTests",
            dependencies: ["XM6Protocol", "XM6AppCore"],
            path: "Tests/XM6AppCoreTests"
        ),
    ]
)
