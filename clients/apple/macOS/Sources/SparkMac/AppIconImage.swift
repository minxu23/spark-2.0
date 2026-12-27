import AppKit

extension AppIcon {
    @MainActor static let images: [AppIcon: NSImage] = {
        var result: [AppIcon: NSImage] = [:]
        for icon in AppIcon.allCases {
            let image = NSImage(size: NSSize(width: 256, height: 256))
            // 小图去掉了细节，供系统在 32 点及以下选用。
            for (name, points) in [(icon.title, 256), (icon.title + "-小", 32)] {
                guard let file = Bundle.spark.url(forResource: name, withExtension: "png", subdirectory: "AppIcons"),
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
        application.applicationIconImage = self == Self.standard ? nil : Self.images[self]
        guard let id = Bundle.main.bundleIdentifier else { return }
        CFPreferencesAppSynchronize(id as CFString)
        DistributedNotificationCenter.default().postNotificationName(Self.changed(id), object: nil, deliverImmediately: true)
        if Bundle.main.bundleURL.pathExtension == "app" { showInFinder(Bundle.main.bundleURL) }
    }

    /// 访达只认写在应用包根目录的自定义图标。它不改动程序和资源，但 codesign --verify --strict 会失败，
    /// 重新签名和打包要用没有打开过的应用。
    /// 选回默认图标时移除，应用包恢复原样。更新安装会换掉应用包，下次启动时补上。
    /// 记录里带路径，因为几份副本共用偏好，各自的图标可能不同。
    @MainActor @discardableResult
    func showInFinder(_ application: URL, defaults: UserDefaults = .standard) -> Bool {
        let key = Self.key + ".finder"
        let record = rawValue + " " + application.path
        let custom = FileManager.default.fileExists(atPath: application.appendingPathComponent("Icon\r").path)
        if self == Self.standard {
            defaults.removeObject(forKey: key)
            return !custom || NSWorkspace.shared.setIcon(nil, forFile: application.path)
        }
        if custom && defaults.string(forKey: key) == record { return true }
        guard let image = finderImage, NSWorkspace.shared.setIcon(image, forFile: application.path) else { return false }
        defaults.set(record, forKey: key)
        return true
    }

    /// 写入文件的图标要有全部标准尺寸，否则系统会记录故障报告。
    @MainActor private var finderImage: NSImage? {
        guard let source = Self.images[self] else { return nil }
        let result = NSImage(size: NSSize(width: 512, height: 512))
        for (points, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
            let pixels = points * scale
            guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
                let context = NSGraphicsContext(bitmapImageRep: bitmap),
                let picture = source.representations.first(where: { ($0.pixelsWide == 64) == (pixels <= 32) }) else { return nil }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            context.imageInterpolation = .high
            picture.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
            NSGraphicsContext.restoreGraphicsState()
            bitmap.size = NSSize(width: points, height: points)
            result.addRepresentation(bitmap)
        }
        return result
    }
}
