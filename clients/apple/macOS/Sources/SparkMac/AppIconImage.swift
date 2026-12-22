import AppKit

extension AppIcon {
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

    /// 运行时替换图标，再通知程序坞插件更新退出后的图标。不改写应用包，以免破坏签名。
    @MainActor func apply(to application: NSApplication = .shared) {
        application.applicationIconImage = self == .stars ? nil : Self.images[self]
        guard let id = Bundle.main.bundleIdentifier else { return }
        CFPreferencesAppSynchronize(id as CFString)
        DistributedNotificationCenter.default().postNotificationName(Self.changed(id), object: nil, deliverImmediately: true)
    }
}
