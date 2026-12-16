import SwiftUI

/// 图形数据由 tools/design.py 从原型同一份路径导出。
struct ToolbarIcon: View {
    let symbol: String
    private static let names = ["sidebar.left":"侧栏", "plus":"收录", "magnifyingglass":"搜索",
        "chevron.left":"返回", "viewfinder":"专注", "star":"星标", "note.text":"我的笔记",
        "books.vertical":"书架", "clock.arrow.circlepath":"复盘", "sun.horizon":"今天",
        "person.crop.circle":"我的", "bookmark":"稍后再读", "number":"主题", "doc.text":"报告",
        "slider.horizontal.3":"设置", "xmark":"关闭"]
    static let icons: [String: NSImage] = {
        guard let url = Bundle.module.url(forResource: "SparkGlyphs", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let paths = try? JSONDecoder().decode([String:String].self, from: data) else { return [:] }
        return paths.compactMapValues { path in
            let svg = """
            <svg xmlns="http://www.w3.org/2000/svg" width="72" height="72" viewBox="0 0 24 24" fill="none" stroke="black" stroke-linecap="round" stroke-linejoin="round" stroke-width="1.65"><path d="\(path)"/></svg>
            """
            let icon = NSImage(data: Data(svg.utf8))
            icon?.size = NSSize(width: 18, height: 18)
            icon?.isTemplate = true
            return icon
        }
    }()
    var body: some View {
        Group {
            if let icon = Self.icons[Self.names[symbol] ?? symbol] {
                Image(nsImage: icon).renderingMode(.template).resizable().frame(width: 18, height: 18)
            } else { Image(systemName: symbol) }
        }.accessibilityHidden(true)
    }
}
