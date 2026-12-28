// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "FireWatch",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "FireWatch", targets: ["FireWatch"]),
    ],
    dependencies: [
        .package(url: "https://github.com/jpsim/Yams.git", exact: "6.4.1"),
        .package(url: "https://github.com/krzyzanowskim/CryptoSwift.git", exact: "1.10.0"),
    ],
    targets: [
        .executableTarget(name: "FireWatch", dependencies: ["CryptoSwift", "Yams"], path: "FireWatch", exclude: ["FireWatch.entitlements"], resources: [.process("Resources")],
                          swiftSettings: [.unsafeFlags(["-Xcc", "-DACCELERATE_NEW_LAPACK"])]),
        .testTarget(name: "FireWatchTests", dependencies: ["FireWatch"], path: "FireWatchTests", resources: [.copy("Fixtures")]),
    ]
)
