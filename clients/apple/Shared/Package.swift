// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SparkCore",
    platforms: [.macOS(.v15), .iOS(.v17)],
    products: [
        .library(name: "SparkCore", targets: ["SparkCore"]),
        // State behind the iPhone and iPad screens. It has no views, so its tests run on a Mac.
        .library(name: "SparkMobile", targets: ["SparkMobile"])
    ],
    targets: [
        .target(name: "SparkCore"),
        .target(name: "SparkMobile", dependencies: ["SparkCore"]),
        .testTarget(name: "SparkCoreTests", dependencies: ["SparkCore"]),
        .testTarget(name: "SparkMobileTests", dependencies: ["SparkMobile"])
    ]
)
