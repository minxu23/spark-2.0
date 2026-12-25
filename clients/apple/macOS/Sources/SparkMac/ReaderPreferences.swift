import AppKit
import SwiftUI

@MainActor @Observable
final class ReaderPreferences {
    struct Layout: Equatable, Codable {
        static let sizeRange = 14.0...32.0
        static let lineRange = 1.35...2.5
        /// Older versions offered 480 to 920. Values below the new range stay as chosen.
        static let widthRange = 480.0...1000.0
        static let widthChoices = 640.0...1000.0
        static let podcastSize = 18.0
        /// Titles are set in the system fonts, SF Pro and 苹方.
        var heading = "system"
        var explicitHeading: Bool?
        static let podcastBody = "LXGWWenKai-Regular"
        /// The text of an article, and what is quoted from it, is set in 霞鹜文楷 until the reader chooses.
        var body = "LXGWWenKai-Regular"
        var explicitBody: Bool? = false
        var scale = 1.0
        var tinted = false
        var size = 19.0
        var explicitSize: Bool?
        var justified = false
        var line = 1.88
        var gap = 1.0
        var width = 840.0
        var explicitWidth: Bool?
        var sheet = "跟随"
        var split = false
        var related = true
        /// Missing in layouts saved before the column existed.
        var column: Bool?
        /// Missing in layouts saved when 666 was the standard width.
        var revision: Int? = 3

        @MainActor var background: Color {
            switch sheet {
            case "云舞白": Theme.cloud
            case "纯白": .white
            case "暖纸": Color(red: 245/255, green: 232/255, blue: 207/255)
            case "深色": Theme.night
            default: Theme.paper
            }
        }
    }

    struct TrialFont {
        let resource: String
        let format: String
        let data: Data
    }

    static let preview = CommandLine.arguments.contains("--preview-reading")
    static var allowsBrowser: Bool { ProcessInfo.processInfo.environment["SPARK_NO_BROWSER"] != "1" }
    private let defaults: UserDefaults?
    private static let key = "demo.reader.layout.v1"
    var layout: Layout {
        didSet {
            var saved = layout
            if trialFonts[saved.heading] != nil {
                saved.heading = persistent.heading
                saved.explicitHeading = persistent.explicitHeading
            }
            if trialFonts[saved.body] != nil {
                saved.body = persistent.body
                saved.explicitBody = persistent.explicitBody
            }
            persistent = saved
            if let data = try? JSONEncoder().encode(saved) { defaults?.set(data, forKey: Self.key) }
        }
    }
    private let selection: PaletteSelection
    var palette: AppPalette {
        get { selection.value }
        set {
            selection.value = newValue
            defaults?.set(newValue.rawValue, forKey: "appearance.palette")
            defaults?.set(newValue.green, forKey: "demo.green")
        }
    }
    var icon: AppIcon {
        didSet { defaults?.set(icon.rawValue, forKey: AppIcon.key) }
    }
    var green: Bool {
        get { palette.green }
        set { palette = newValue ? .pine : .cloud }
    }
    var accent: Color { palette.accentColor }
    var signal: Color { palette.signalColor }
    var control: Color { palette.controlColor }
    private(set) var faces: [(id: String, label: String)] = []
    private(set) var trialFonts: [String: TrialFont] = [:]
    private var persistent = Layout()
    var usesTemporaryFont: Bool { trialFonts[layout.heading] != nil || trialFonts[layout.body] != nil }

    private static let registerBundledFonts: Void = {
        for file in ["LXGWWenKai-Regular.ttf", "SourceHanSansCN-Medium.otf"] {
            if let url = Bundle.module.url(forResource: file, withExtension: nil, subdirectory: "Fonts") {
                CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            }
        }
    }()

    init(defaults: UserDefaults? = .standard, selection: PaletteSelection = PaletteSelection()) {
        self.defaults = defaults
        self.selection = selection
        icon = defaults?.string(forKey: AppIcon.key).flatMap(AppIcon.init(rawValue:)) ?? .stars
        selection.value = defaults?.string(forKey: "appearance.palette").flatMap(AppPalette.init(rawValue:))
            ?? ((defaults?.bool(forKey: "demo.green") ?? false) ? .pine : .cloud)
        var value = Layout()
        if let data = defaults?.data(forKey: Self.key), let saved = try? JSONDecoder().decode(Layout.self, from: data) {
            value = saved
            if saved.revision == nil, saved.width == 666 { value.width = Layout().width }
            if (saved.revision ?? 0) < 3 {
                // 宋体 was the standard face then. Saved without a choice of the reader's, it follows the new one.
                let former = "STSongti-SC-Regular"
                if saved.explicitHeading != true, saved.heading == former { value.heading = Layout().heading }
                if saved.explicitBody != true, saved.body == former { value.body = Layout().body }
            }
            value.revision = Layout().revision
        } else if let old = defaults?.object(forKey: "demo.readingFontSize") as? Double {
            value.size = old
            value.explicitSize = true
        }
        value.size = Self.clamped(value.size, to: Layout.sizeRange, fallback: 19)
        value.line = Self.clamped(value.line, to: Layout.lineRange, fallback: 1.88)
        value.width = Self.clamped(value.width, to: Layout.widthRange, fallback: Layout().width)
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
        if value.heading != "system" && !available.contains(where: { $0.0 == value.heading }) { value.heading = Layout().heading }
        if value.body != "system" && !available.contains(where: { $0.0 == value.body }) {
            value.body = available.contains { $0.0 == Layout().body } ? Layout().body : "system"
        }
        layout = value
        persistent = value
        faces = available + [("system", "系统字体")]
    }

    /// Bold words in a face with no bold of its own are set in 苹方半粗, not drawn thicker.
    static let boldStandIn = "PingFangSC-Semibold"

    /// The bundled faces and an imported file have one weight each.
    static func hasNoBold(_ name: String, imported: Bool = false) -> Bool {
        if name == "system" { return false }
        if imported || name == Layout.podcastBody || name == "SourceHanSansCN-Medium" { return true }
        guard let family = NSFont(name: name, size: 16)?.familyName,
              let members = NSFontManager.shared.availableMembers(ofFontFamily: family) else { return false }
        // The third entry of a member is its weight, 5 being regular.
        return !members.contains { ($0.dropFirst(2).first as? Int ?? 0) >= 8 }
    }

    static let fontExtensions = ["ttf", "otf", "woff", "woff2"]
    static let fontLimit = 32 * 1024 * 1024

    static func validFontHeader(_ data: Data, format: String) -> Bool {
        guard (12...fontLimit).contains(data.count) else { return false }
        func number(_ offset: Int, _ length: Int = 4) -> Int {
            data.dropFirst(offset).prefix(length).reduce(0) { ($0 << 8) | Int($1) }
        }
        let signature = number(0)
        switch format {
        case "ttf": return signature == 0x00010000 || signature == 0x74727565
        case "otf": return signature == 0x4f54544f
        case "woff", "woff2":
            let v2 = format == "woff2"
            let header = v2 ? 48 : 44
            guard data.count > header, signature == (v2 ? 0x774f4632 : 0x774f4646),
                  [0x00010000, 0x4f54544f, 0x74727565].contains(number(4)),
                  number(8) == data.count, number(14, 2) == 0 else { return false }
            let tables = number(12, 2)
            let expanded = number(16)
            guard (1...4095).contains(tables), expanded <= fontLimit,
                  expanded > 12 + 16 * tables else { return false }
            if v2 {
                return number(20) > 0 && header + tables * 2 + number(20) <= data.count
            }
            let directoryEnd = header + tables * 20
            guard directoryEnd < data.count else { return false }
            var total = 12 + tables * 16
            for index in 0..<tables {
                let entry = header + index * 20
                let offset = number(entry + 4)
                let compressed = number(entry + 8)
                let original = number(entry + 12)
                guard offset >= directoryEnd, offset + compressed <= data.count,
                      compressed <= original else { return false }
                total += (original + 3) & ~3
            }
            return total == expanded
        default: return false
        }
    }

    func addFont(_ url: URL) throws -> String {
        let format = url.pathExtension.lowercased()
        guard url.isFileURL, Self.fontExtensions.contains(format) else { throw CocoaError(.fileReadUnsupportedScheme) }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let limit = Self.fontLimit
        let file = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard file.isRegularFile == true, let size = file.fileSize, (1...limit).contains(size) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: limit + 1), data.count == size,
              Self.validFontHeader(data, format: format),
              let provider = CGDataProvider(data: data as CFData),
              let font = CGFont(provider), let postScript = font.postScriptName as String?,
              !postScript.isEmpty, postScript != "system", font.numberOfGlyphs > 1,
              CTFontCopyTable(CTFontCreateWithGraphicsFont(font, 18, nil, nil), 0x636d6170, []) != nil else {
            throw CocoaError(.fileReadCorruptFile)
        }
        if let existing = trialFonts[postScript], existing.data != data {
            throw CocoaError(.fileReadCorruptFile)
        }
        if faces.contains(where: { $0.id == postScript }) { return postScript }
        if NSFont(name: postScript, size: 18) == nil {
            guard CTFontManagerRegisterGraphicsFont(font, nil) else { throw CocoaError(.fileReadCorruptFile) }
            guard NSFont(name: postScript, size: 18)?.fontName == postScript else {
                CTFontManagerUnregisterGraphicsFont(font, nil)
                throw CocoaError(.fileReadCorruptFile)
            }
        }
        trialFonts[postScript] = TrialFont(resource: "trial-" + UUID().uuidString, format: format, data: data)
        faces.append((postScript, font.fullName as String? ?? postScript))
        return postScript
    }

    func setBody(_ name: String) {
        var next = layout
        next.body = name
        next.explicitBody = true
        layout = next
    }

    func setHeading(_ name: String) {
        var next = layout
        next.heading = name
        next.explicitHeading = true
        layout = next
    }

    func readingLayout(podcast: Bool) -> Layout {
        guard podcast else { return layout }
        let defaults = Layout()
        var style = layout
        // 旧版没有记录是否明确选过 19，按原默认值迁移。
        if style.explicitSize != true && style.size == defaults.size { style.size = Layout.podcastSize }
        // A missing flag belongs to an older saved layout. Preserve its font.
        if style.explicitBody == false && style.body == defaults.body {
            style.body = faces.contains { $0.id == Layout.podcastBody } ? Layout.podcastBody : "system"
        }
        return style
    }

    func setSize(_ size: Double) {
        var next = layout
        next.size = size
        next.explicitSize = true
        layout = next
    }

    func setWidth(_ width: Double) {
        var next = layout
        next.width = width
        next.explicitWidth = true
        layout = next
    }

    private static func clamped(_ value: Double, to bounds: ClosedRange<Double>, fallback: Double) -> Double {
        value.isFinite ? min(bounds.upperBound, max(bounds.lowerBound, value)) : fallback
    }

    var briefHeading: String {
        layout.heading
    }

    func briefFont(_ size: CGFloat, _ weight: Font.Weight) -> Font {
        if briefHeading == "system" || briefHeading == "PingFangSC-Regular" {
            return .system(size: size, weight: weight)
        }
        return .custom(briefHeading, fixedSize: size).weight(weight)
    }

    func reset() {
        var fresh = Layout()
        if !faces.contains(where: { $0.id == fresh.body }) { fresh.body = "system" }
        layout = fresh
    }
}

extension View {
    // 内置思源黑体只有 Medium 字重。为浏览器会合成粗体的标题补半点笔画。
    func headingInk(_ face: String, color: Color) -> some View {
        foregroundStyle(color)
            .shadow(color: face == "SourceHanSansCN-Medium" ? color.opacity(0.42) : .clear,
                    radius: 0, x: 0.5, y: 0)
    }

    /// The app sets its text as Simplified Chinese, so that the system font puts 「，」 and 「。」 at the lower left.
    /// The Chinese faces do that by themselves, and with the language SwiftUI adds half a character after each sign.
    func chineseSigns(_ face: String) -> some View {
        typesettingLanguage(.automatic, isEnabled: face != "system" && face != "PingFangSC-Regular")
    }
}
