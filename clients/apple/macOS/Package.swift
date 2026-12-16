// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SparkMac",
    platforms: [.macOS(.v15)],
    products: [.executable(name: "SparkMac", targets: ["SparkMac"])],
    targets: [
        .executableTarget(name: "SparkMac", resources: [.copy("海边书房.png"), .copy("Fonts"), .copy("SparkGlyphs.json"), .copy("ReaderAssets")]),
        .testTarget(name: "SparkMacTests", dependencies: ["SparkMac"])
    ]
)
