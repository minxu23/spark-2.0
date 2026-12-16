import AppKit
import SwiftUI

@MainActor @Observable
final class ReaderPreferences {
    struct Layout: Equatable, Codable {
        var heading = "STSongti-SC-Regular"
        var explicitHeading: Bool?
        var body = "STSongti-SC-Regular"
        var scale = 1.0
        var tinted = false
        var size = 19.0
        var justified = false
        var line = 1.88
        var gap = 1.0
        var width = 666.0
        var sheet = "跟随"
        var split = false
        var related = true

        var background: Color {
            switch sheet {
            case "云舞白": Theme.cloud
            case "纯白": .white
            case "暖纸": Color(red: 245/255, green: 232/255, blue: 207/255)
            case "深色": Theme.night
            default: Theme.paper
            }
        }
    }

    static let preview = CommandLine.arguments.contains("--preview-reading")
    private let defaults: UserDefaults?
    private static let key = "demo.reader.layout.v1"
    var layout: Layout {
        didSet {
            var saved = layout
            if temporary.contains(saved.heading) { saved.heading = persistent.heading }
            if temporary.contains(saved.body) { saved.body = persistent.body }
            persistent = saved
            if let data = try? JSONEncoder().encode(saved) { defaults?.set(data, forKey: Self.key) }
        }
    }
    var green: Bool {
        didSet { defaults?.set(green, forKey: "demo.green") }
    }
    var accent: Color { green ? Theme.green : Theme.accent }
    var signal: Color { green ? Theme.green : Theme.signalBlue }
    var control: Color { green ? Theme.green : Theme.controlBlue }
    private(set) var faces: [(id: String, label: String)] = []
    private var temporary: Set<String> = []
    private var persistent = Layout()
    var usesTemporaryFont: Bool { temporary.contains(layout.heading) || temporary.contains(layout.body) }

    private static let registerBundledFonts: Void = {
        for file in ["LXGWWenKai-Regular.ttf", "SourceHanSansCN-Medium.otf"] {
            if let url = Bundle.module.url(forResource: file, withExtension: nil, subdirectory: "Fonts") {
                CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            }
        }
    }()

    init(defaults: UserDefaults? = .standard) {
        self.defaults = defaults
        green = defaults?.bool(forKey: "demo.green") ?? false
        var value = Layout()
        if let data = defaults?.data(forKey: Self.key), let saved = try? JSONDecoder().decode(Layout.self, from: data) {
            value = saved
        } else if let old = defaults?.object(forKey: "demo.readingFontSize") as? Double {
            value.size = min(32, max(14, old))
        }
        _ = Self.registerBundledFonts
        let candidates = [
            ("STSongti-SC-Regular", "宋体"), ("LXGWWenKai-Regular", "霞鹜文楷"),
            ("SourceHanSansCN-Medium", "思源黑体"), ("PingFangSC-Regular", "苹方"),
            ("STKaitiSC-Regular", "楷体"), ("STFangsong", "仿宋"), ("STYuanti-SC-Regular", "圆体"),
            ("FZLTXHK--GBK1-0", "兰亭黑"), ("STLibianSC-Regular", "隶变"),
            ("Weibei-SC-Bold", "魏碑"), ("STXingkaiSC-Light", "行楷"),
            ("HiraginoSansGB-W3", "冬青黑体"), ("STHeitiSC-Medium", "华文黑体"),
            ("SourceHanSerifSC-Regular", "思源宋体"), ("LXGWWenKaiScreen-Regular", "霞鹜文楷屏幕阅读版")
        ]
        let available = candidates.filter { NSFont(name: $0.0, size: 18) != nil }
        let fallback = available.first?.0 ?? "system"
        if value.heading != "system" && !available.contains(where: { $0.0 == value.heading }) { value.heading = fallback }
        if value.body != "system" && !available.contains(where: { $0.0 == value.body }) { value.body = fallback }
        layout = value
        persistent = value
        faces = available + [("system", "系统字体")]
    }

    func addFont(_ url: URL) throws -> String {
        guard ["ttf", "otf"].contains(url.pathExtension.lowercased()) else { throw CocoaError(.fileReadUnsupportedScheme) }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let provider = CGDataProvider(data: try Data(contentsOf: url) as CFData),
              let font = CGFont(provider), let postScript = font.postScriptName as String? else {
            throw CocoaError(.fileReadCorruptFile)
        }
        if faces.contains(where: { $0.id == postScript }) { return postScript }
        if NSFont(name: postScript, size: 18) == nil {
            guard CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil) else { throw CocoaError(.fileReadCorruptFile) }
        }
        temporary.insert(postScript)
        faces.append((postScript, font.fullName as String? ?? postScript))
        return postScript
    }

    var briefHeading: String {
        layout.heading == "STSongti-SC-Regular" && layout.explicitHeading != true ? "PingFangSC-Regular" : layout.heading
    }

    func briefFont(_ size: CGFloat, _ weight: Font.Weight) -> Font {
        if briefHeading == "system" || briefHeading == "PingFangSC-Regular" {
            return .system(size: size, weight: weight)
        }
        return .custom(briefHeading, fixedSize: size).weight(weight)
    }

    func reset() {
        let fallback = faces.first?.id ?? "system"
        layout = Layout(heading: fallback, body: fallback)
    }
}

extension View {
    // 内置思源黑体只有 Medium 字重。为浏览器会合成粗体的标题补半点笔画。
    func headingInk(_ face: String, color: Color) -> some View {
        foregroundStyle(color)
            .shadow(color: face == "SourceHanSansCN-Medium" ? color.opacity(0.42) : .clear,
                    radius: 0, x: 0.5, y: 0)
    }
}
