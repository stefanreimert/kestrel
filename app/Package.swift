// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Kestrel",
    defaultLocalization: "nl",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Kestrel", targets: ["Kestrel"]),
        .library(name: "KestrelCore", targets: ["KestrelCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.12.0"),
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", from: "1.21.0"),
    ],
    targets: [
        .target(
            name: "KestrelCore",
            dependencies: [.product(name: "GRDB", package: "GRDB.swift")],
            resources: [.process("Resources")]
        ),
        .executableTarget(
            name: "Kestrel",
            dependencies: ["KestrelCore", .product(name: "SwiftTerm", package: "SwiftTerm")],
            resources: [.process("Resources")]
        ),
        .testTarget(
            name: "KestrelCoreTests",
            dependencies: ["KestrelCore"]
        ),
    ]
)
