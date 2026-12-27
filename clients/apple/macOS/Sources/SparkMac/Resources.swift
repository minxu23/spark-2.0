import Foundation

extension Bundle {
    /// 打包后的应用把资源放在 Contents/Resources。SwiftPM 生成的 `.module` 不看这里，
    /// 找不到时退回编译那台电脑上的路径，别人的电脑上没有这个路径。
    static let spark: Bundle = Bundle.main.resourceURL
        .flatMap { Bundle(url: $0.appendingPathComponent("SparkMac_SparkMac.bundle")) } ?? .module
}
