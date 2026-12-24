// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SparkMac",
    platforms: [.macOS(.v15)],
    products: [.executable(name: "SparkMac", targets: ["SparkMac"])],
    dependencies: [
        .package(path: "../../../packages/ingestion"),
        .package(path: "../Shared")
    ],
    targets: [
        .executableTarget(
            name: "SparkMac",
            dependencies: [
                .product(name: "SparkIngestion", package: "ingestion"),
                .product(name: "SparkCore", package: "Shared"),
                .product(name: "SparkMobile", package: "Shared"),
                .product(name: "SparkCapture", package: "Shared")
            ],
            resources: [.copy("海边书房.png"), .copy("Fonts"), .copy("SparkGlyphs.json"), .copy("ReaderAssets"), .copy("ThemeArt"), .copy("AppIcons")]
        ),
        .testTarget(name: "SparkMacTests", dependencies: ["SparkMac"])
    ]
)
