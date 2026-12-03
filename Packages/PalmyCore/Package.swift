// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PalmyCore",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(name: "PalmyCore", targets: ["PalmyCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift", exact: "7.12.0"),
    ],
    targets: [
        .target(
            name: "PalmyCore",
            dependencies: [
                .product(name: "GRDB", package: "GRDB.swift"),
            ]
        ),
        .testTarget(
            name: "PalmyCoreTests",
            dependencies: ["PalmyCore"]
        ),
    ]
)
