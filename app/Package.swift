// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Kestrel",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Kestrel", targets: ["Kestrel"]),
        .library(name: "KestrelCore", targets: ["KestrelCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.12.0"),
    ],
    targets: [
        .target(
            name: "KestrelCore",
            dependencies: [.product(name: "GRDB", package: "GRDB.swift")]
        ),
        .executableTarget(
            name: "Kestrel",
            dependencies: ["KestrelCore"]
        ),
        .testTarget(
            name: "KestrelCoreTests",
            dependencies: ["KestrelCore"]
        ),
    ]
)
