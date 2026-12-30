// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SparkCore",
    platforms: [.macOS(.v15), .iOS(.v17)],
    products: [
        .library(name: "SparkCore", targets: ["SparkCore"]),
        // Reads the text of a web page. Mac and phone use the same rules.
        .library(name: "SparkCapture", targets: ["SparkCapture"]),
        // State behind the iPhone and iPad screens. It has no views, so its tests run on a Mac.
        .library(name: "SparkMobile", targets: ["SparkMobile"])
    ],
    targets: [
        .target(name: "SparkCore"),
        .target(name: "SparkCapture"),
        .target(name: "SparkMobile", dependencies: ["SparkCore", "SparkCapture"], resources: [.copy("VisiblePage.js")]),
        .testTarget(name: "SparkCoreTests", dependencies: ["SparkCore"]),
        .testTarget(name: "SparkMobileTests", dependencies: ["SparkMobile"], resources: [.copy("Fixtures")])
    ]
)
