import SwiftUI

public extension View {
    /// 日期、篇数、期数这类短行：不让系统在数字和汉字之间自动留缝。字形仍是简体。
    /// 只对运行时的字符串（Text(verbatim:)、Text(String)）有效，直接写在 Text("…") 里的字看应用包语言；
    /// 连续的全角标点会比平时宽一些，所以不要用在正文、摘要和整句提示上。
    func tightDigits() -> some View { typesettingLanguage(.init(identifier: "zh-Latn")) }
}
