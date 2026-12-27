import Foundation

// 应用和程序坞插件共用，只依赖 Foundation。
enum AppIcon: String, CaseIterable, Identifiable {
    case stars, sea, book, stroke, paper, page
    var id: String { rawValue }
    /// 安装包自带的图标，没有选过的人看到它。
    static let standard = AppIcon.stroke
    var title: String {
        switch self {
        case .stars: "双星"
        case .sea: "星映海面"
        case .book: "书中光"
        case .stroke: "一笔成星"
        case .paper: "纸上一笔"
        case .page: "翻页见夜空"
        }
    }

    /// 程序坞插件按同一键名读取选择，收到通知后刷新。
    static let key = "appearance.icon"
    static func changed(_ application: String) -> Notification.Name { .init(application + ".icon-changed") }
}
