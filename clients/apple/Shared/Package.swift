// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SparkCore",
    platforms: [.macOS(.v15), .iOS(.v17)],
    products: [.library(name: "SparkCore", targets: ["SparkCore"])],
    targets: [
        .target(name: "SparkCore"),
        .testTarget(name: "SparkCoreTests", dependencies: ["SparkCore"])
    ]
)
