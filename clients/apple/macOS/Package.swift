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
        .target(name: "SparkUSB", linkerSettings: [.linkedFramework("IOKit")]),
        .executableTarget(
            name: "SparkMac",
            dependencies: [
                "SparkUSB",
                .product(name: "SparkIngestion", package: "ingestion"),
                .product(name: "SparkCore", package: "Shared"),
                .product(name: "SparkMobile", package: "Shared"),
                .product(name: "SparkCapture", package: "Shared")
            ],
            resources: [.copy("海边书房.png"), .copy("Fonts"), .copy("SparkGlyphs.json"), .copy("ReaderAssets"), .copy("ThemeArt"), .copy("AppIcons")]
        ),
        // 系统分享菜单里的 Spark。打包脚本把它装进应用的 PlugIns。
        .executableTarget(
            name: "SparkShare",
            dependencies: [.product(name: "SparkMobile", package: "Shared")],
            path: "Share",
            exclude: ["Info.plist", "Share.entitlements"],
            linkerSettings: [.unsafeFlags(["-Xlinker", "-e", "-Xlinker", "_NSExtensionMain"])]
        ),
        .testTarget(name: "SparkMacTests", dependencies: ["SparkMac"])
    ]
)
