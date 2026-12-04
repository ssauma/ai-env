// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AIEnv",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "AIEnvCore",
            targets: ["AIEnvCore"]
        ),
        .executable(
            name: "AIEnvApp",
            targets: ["AIEnvApp"]
        ),
        .executable(
            name: "ai-env-mcp",
            targets: ["AIEnvMCP"]
        )
    ],
    targets: [
        .target(
            name: "AIEnvCore",
            resources: [
                .process("Resources")
            ]
        ),
        .executableTarget(
            name: "AIEnvApp",
            dependencies: ["AIEnvCore"]
        ),
        .executableTarget(
            name: "AIEnvMCP",
            dependencies: ["AIEnvCore"]
        ),
        .testTarget(
            name: "AIEnvCoreTests",
            dependencies: ["AIEnvCore"]
        )
    ]
)
