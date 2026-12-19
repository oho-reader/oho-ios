// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "OhoCore",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(
            name: "OhoCore",
            targets: ["OhoCore"]
        )
    ],
    targets: [
        .target(
            name: "OhoCore",
            path: "Packages/OhoCore/Sources/OhoCore"
        ),
        .testTarget(
            name: "OhoCoreTests",
            dependencies: ["OhoCore"],
            path: "Packages/OhoCore/Tests/OhoCoreTests"
        ),
    ]
)
