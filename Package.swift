// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "ExcalidrawLocal",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "ExcalidrawLocal", targets: ["ExcalidrawLocal"]),
        .executable(name: "excalidraw-mcp", targets: ["ExcalidrawMCP"])
    ],
    dependencies: [
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", exact: "0.12.0"),
        .package(url: "https://github.com/apple/swift-nio.git", exact: "2.88.0")
    ],
    targets: [
        .target(name: "LocalCore"),
        .target(name: "LocalMCP", dependencies: ["LocalCore", .product(name: "MCP", package: "swift-sdk")]),
        .target(name: "LocalHTTP", dependencies: [
            "LocalCore", "LocalMCP", .product(name: "MCP", package: "swift-sdk"),
            .product(name: "NIOCore", package: "swift-nio"),
            .product(name: "NIOPosix", package: "swift-nio"),
            .product(name: "NIOHTTP1", package: "swift-nio")
        ]),
        .executableTarget(name: "ExcalidrawLocal", dependencies: ["LocalCore", "LocalHTTP", "LocalMCP"]),
        .executableTarget(name: "ExcalidrawMCP", dependencies: [
            "LocalCore", "LocalMCP",
            .product(name: "MCP", package: "swift-sdk")
        ]),
        .testTarget(name: "LocalTests", dependencies: ["LocalCore", "LocalMCP", "LocalHTTP", .product(name: "MCP", package: "swift-sdk")])
    ]
)
