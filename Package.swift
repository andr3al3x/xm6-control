// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "XM6Control",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "XM6Protocol", targets: ["XM6Protocol"]),
        .executable(name: "XM6Control", targets: ["XM6Control"])
    ],
    targets: [
        .target(
            name: "XM6Protocol",
            path: "Sources/XM6Protocol"
        ),
        .executableTarget(
            name: "XM6Control",
            dependencies: ["XM6Protocol"],
            path: "Sources/XM6Control",
            linkerSettings: [
                .linkedFramework("IOBluetooth"),
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .testTarget(
            name: "XM6ProtocolTests",
            dependencies: ["XM6Protocol"],
            path: "Tests/XM6ProtocolTests"
        )
    ]
)
