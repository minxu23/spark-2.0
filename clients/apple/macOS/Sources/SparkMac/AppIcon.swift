import AppKit
import SwiftUI

enum AppIcon: String, CaseIterable, Identifiable {
    case stars, sea, book, stroke, paper, page
    var id: String { rawValue }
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

    @MainActor static let images: [AppIcon: NSImage] = {
        var result: [AppIcon: NSImage] = [:]
        for icon in AppIcon.allCases {
            let image = NSImage(size: NSSize(width: 256, height: 256))
            // 小图去掉了细节，供系统在 32 点及以下选用。
            for (name, points) in [(icon.title, 256), (icon.title + "-小", 32)] {
                guard let file = Bundle.module.url(forResource: name, withExtension: "png", subdirectory: "AppIcons"),
                      let data = try? Data(contentsOf: file),
                      let picture = NSBitmapImageRep(data: data) else { continue }
                picture.size = NSSize(width: points, height: points)
                image.addRepresentation(picture)
            }
            if !image.representations.isEmpty { result[icon] = image }
        }
        return result
    }()

    /// 只替换运行中的图标，不改写应用包，以免破坏签名。双星与安装包图标相同，交还给系统。
    @MainActor func apply(to application: NSApplication = .shared) {
        application.applicationIconImage = self == .stars ? nil : Self.images[self]
    }
}
