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

    /// 运行时替换图标，再通知程序坞插件更新退出后的图标，最后更新访达中的图标。
    @MainActor func apply(to application: NSApplication = .shared) {
        application.applicationIconImage = self == .stars ? nil : Self.images[self]
        guard let id = Bundle.main.bundleIdentifier else { return }
        CFPreferencesAppSynchronize(id as CFString)
        DistributedNotificationCenter.default().postNotificationName(Self.changed(id), object: nil, deliverImmediately: true)
        if Bundle.main.bundleURL.pathExtension == "app" { showInFinder(Bundle.main.bundleURL) }
    }

    /// 访达只认写在应用包根目录的自定义图标。它不改动程序和资源，但 codesign --verify 会报告多出的文件。
    /// 选回双星时移除，应用包恢复原样。更新安装会换掉应用包，下次启动时按已存的选择补上。
    @MainActor @discardableResult
    func showInFinder(_ application: URL, defaults: UserDefaults = .standard) -> Bool {
        let key = Self.key + ".finder"
        let custom = FileManager.default.fileExists(atPath: application.appendingPathComponent("Icon\r").path)
        if self == .stars {
            defaults.removeObject(forKey: key)
            return !custom || NSWorkspace.shared.setIcon(nil, forFile: application.path)
        }
        if custom && defaults.string(forKey: key) == rawValue { return true }
        guard let image = Self.images[self], NSWorkspace.shared.setIcon(image, forFile: application.path) else { return false }
        defaults.set(rawValue, forKey: key)
        return true
    }
}
