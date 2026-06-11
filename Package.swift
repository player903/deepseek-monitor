// swift-tools-version: 5.9

import PackageDescription

let package = Package(
    name: "DeepSeekMenuMonitor",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(
            name: "DeepSeekMenuMonitor",
            targets: ["DeepSeekMenuMonitor"]
        )
    ],
    targets: [
        .executableTarget(
            name: "DeepSeekMenuMonitor",
            dependencies: [],
            linkerSettings: [
                .linkedFramework("WebKit")
            ]
        )
    ]
)
