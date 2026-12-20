// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "FireWatch",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "FireWatch", targets: ["FireWatch"]),
    ],
    targets: [
        .executableTarget(name: "FireWatch", path: "FireWatch", exclude: ["FireWatch.entitlements"], resources: [.process("Resources")]),
        .testTarget(name: "FireWatchTests", dependencies: ["FireWatch"], path: "FireWatchTests"),
    ]
)
