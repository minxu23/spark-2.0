// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SparkIngestion",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [.library(name: "SparkIngestion", targets: ["SparkIngestion"])],
    targets: [.target(name: "SparkIngestion")]
)
