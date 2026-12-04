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
        .testTarget(
            name: "AIEnvCoreTests",
            dependencies: ["AIEnvCore"]
        )
    ]
)
