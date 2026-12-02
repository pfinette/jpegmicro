// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "JPEGmicro",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(name: "JPEGmicro", path: "Sources/JPEGmicro"),
    ]
)
