// 程序坞在 Spark 退出后加载这个插件，显示用户在「阅读与外观」里选的图标。
// 与 AppIcon.swift 一起由 tools/build-mac-demo.sh 编译，只读取偏好和图片。
import AppKit

@objc(SparkDockTile) final class SparkDockTile: NSObject, NSDockTilePlugIn {
    private var observer: NSObjectProtocol?

    func setDockTile(_ dockTile: NSDockTile?) {
        if let observer { DistributedNotificationCenter.default().removeObserver(observer) }
        observer = nil
        // <应用>/Contents/PlugIns/SparkDockTile.docktileplugin
        let folder = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        guard let dockTile, let app = Bundle(url: folder), let id = app.bundleIdentifier else { return }
        Self.update(dockTile, app: app, id: id)
        observer = DistributedNotificationCenter.default().addObserver(
            forName: AppIcon.changed(id), object: nil, queue: .main
        ) { _ in Self.update(dockTile, app: app, id: id) }
    }

    private static func update(_ tile: NSDockTile, app: Bundle, id: String) {
        CFPreferencesAppSynchronize(id as CFString)
        let saved = CFPreferencesCopyAppValue(AppIcon.key as CFString, id as CFString) as? String
        let icon = saved.flatMap(AppIcon.init(rawValue:)) ?? .standard
        if icon != .standard,
           let resources = app.url(forResource: "SparkMac_SparkMac", withExtension: "bundle").flatMap(Bundle.init(url:)),
           let file = resources.url(forResource: icon.title, withExtension: "png", subdirectory: "AppIcons"),
           let image = NSImage(contentsOf: file) {
            let view = NSImageView(image: image)
            view.imageScaling = .scaleProportionallyUpOrDown
            tile.contentView = view
        } else {
            tile.contentView = nil
        }
        tile.display()
    }
}
