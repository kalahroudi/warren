// swift-tools-version: 6.0
// SPDX-License-Identifier: Apache-2.0

import PackageDescription

let package = Package(
    name: "Warren",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "WarrenCore", targets: ["WarrenCore"]),
        .executable(name: "WarrenApp", targets: ["WarrenApp"]),
        .executable(name: "warrend", targets: ["WarrenDaemon"]),
        .executable(name: "warren", targets: ["WarrenCLI"]),
    ],
    dependencies: [
        .package(url: "https://github.com/dduan/TOMLDecoder.git", from: "0.4.5"),
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", exact: "0.12.1"),
    ],
    targets: [
        .target(name: "WarrenCore", dependencies: [.product(name: "TOMLDecoder", package: "TOMLDecoder")]),
        .executableTarget(name: "WarrenApp", dependencies: ["WarrenCore"]),
        .executableTarget(name: "WarrenDaemon", dependencies: ["WarrenCore"]),
        .target(name: "WarrenMCP", dependencies: [
            "WarrenCore",
            .product(name: "MCP", package: "swift-sdk"),
        ]),
        .executableTarget(name: "WarrenCLI", dependencies: ["WarrenCore", "WarrenMCP"]),
        .testTarget(name: "WarrenCoreTests", dependencies: ["WarrenCore"]),
        .testTarget(
            name: "WarrenMCPTests",
            dependencies: ["WarrenMCP", "WarrenCore", .product(name: "MCP", package: "swift-sdk")]
        ),
    ]
)
