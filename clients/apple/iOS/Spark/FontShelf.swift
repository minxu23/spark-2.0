import CoreText
import SparkMobile
import SwiftUI

/// Typefaces from the system, the app bundle, Apple downloads, and imported files.
@Observable final class FontShelf {
    static let shared = FontShelf()

    struct Face: Identifiable, Hashable {
        /// The PostScript name.
        let id: String
        let title: String
        var file: URL?
    }

    /// Apple keeps these and fetches one when it is chosen. The same list as on the Mac.
    static let downloads = [("STSongti-SC-Regular", "宋体"), ("STKaitiSC-Regular", "楷体"), ("STFangsong", "仿宋"), ("STYuanti-SC-Regular", "圆体"),
                            ("FZLTXHK--GBK1-0", "兰亭黑"), ("STLibianSC-Regular", "隶变"), ("Weibei-SC-Bold", "魏碑"), ("STXingkaiSC-Light", "行楷")]
        .map { Face(id: $0.0, title: $0.1) }
    /// Open fonts that come with the app. They are the files of the Mac app.
    private static let bundled = [("LXGWWenKai-Regular", "ttf", "霞鹜文楷"), ("SourceHanSansCN-Medium", "otf", "思源黑体")]
    /// Listed only where this system has them.
    private static let extras = [("HiraginoSansGB-W3", "冬青黑体"), ("STHeitiSC-Medium", "华文黑体")]
    private static let limit = 32 * 1024 * 1024
    private static let folder = URL.applicationSupportDirectory.appending(path: "Fonts")

    private(set) var added = [Face]()
    private(set) var loading = Set<String>()
    private(set) var problem: String?
    private(set) var version = 0

    private init() {
        for (name, type, _) in Self.bundled {
            if let file = Bundle.main.url(forResource: name, withExtension: type) { CTFontManagerRegisterFontsForURL(file as CFURL, .process, nil) }
        }
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: nil)) ?? []
        for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            if let face = Self.face(file), CTFontManagerRegisterFontsForURL(file as CFURL, .process, nil) { added.append(face) }
        }
    }

    var faces: [Face] {
        let own = Self.bundled.map { Face(id: $0.0, title: $0.2) } + Self.extras.map { Face(id: $0.0, title: $0.1) }
        return [Face(id: ReadingStyle.systemFont, title: "苹方（系统）")] + own.filter { has($0.id) } + Self.downloads + added
    }

    func has(_ id: String) -> Bool {
        _ = version
        return id == ReadingStyle.systemFont || UIFont(name: id, size: 12)?.fontName == id
    }

    /// A font that is missing leaves the choice alone and shows the system type meanwhile.
    func font(_ id: String, size: Double, weight: UIFont.Weight) -> UIFont {
        guard id != ReadingStyle.systemFont, let font = UIFont(name: id, size: size), font.fontName == id else {
            return .systemFont(ofSize: size, weight: weight)
        }
        guard weight.rawValue > UIFont.Weight.regular.rawValue,
              let bold = font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(.traitBold)) else { return font }
        let result = UIFont(descriptor: bold, size: size)
        return result.familyName == font.familyName && result.fontName != font.fontName ? result : font
    }

    /// Whether the font has a bold of its own. The system's type does, and so does one that is missing, which the system's stands in for.
    func hasBold(_ id: String) -> Bool {
        guard id != ReadingStyle.systemFont, has(id) else { return true }
        return font(id, size: 12, weight: .bold).fontName != font(id, size: 12, weight: .regular).fontName
    }

    /// Apple keeps these fonts on its own servers. One that was fetched before only has to be switched on.
    func prepare(_ id: String) {
        guard Self.downloads.contains(where: { $0.id == id }), !has(id), loading.insert(id).inserted else { return }
        problem = nil
        let wanted = [CTFontDescriptorCreateWithAttributes([kCTFontNameAttribute: id] as CFDictionary)] as CFArray
        CTFontDescriptorMatchFontDescriptorsWithProgressHandler(wanted, nil) { @Sendable state, _ in
            switch state {
            case .didFinish: Task { @MainActor in FontShelf.shared.finished(id) }
            case .didFailWithError: Task { @MainActor in FontShelf.shared.failed(id) }
            default: break
            }
            return true
        }
    }

    private func finished(_ id: String) {
        guard loading.remove(id) != nil else { return }
        version += 1
        if !has(id) { problem = "这个字体没有下载成功，先用系统字体显示。" }
    }

    private func failed(_ id: String) {
        loading.remove(id)
        problem = "这个字体没有下载成功，请检查网络后重新选择。先用系统字体显示。"
    }

    /// Copies a font file into the app and returns its name.
    func add(_ url: URL) -> String? {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        problem = nil
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= Self.limit, let face = Self.face(url) else {
            problem = "没有加入这个字体。请选择32 MB 以内、没有损坏的 TTF 或 OTF 文件。"
            return nil
        }
        if has(face.id) || faces.contains(where: { $0.id == face.id })
            || Self.bundled.contains(where: { $0.0 == face.id }) {
            problem = "已有同名字体「\(face.title)」。请从列表里选用。"
            return nil
        }
        let file = Self.folder.appending(path: UUID().uuidString + "." + url.pathExtension.lowercased())
        do {
            try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: url, to: file)
        } catch {
            problem = "没有存下这个字体，请检查剩余空间。"
            return nil
        }
        guard CTFontManagerRegisterFontsForURL(file as CFURL, .process, nil) else {
            try? FileManager.default.removeItem(at: file)
            problem = "系统没有接受这个字体文件。"
            return nil
        }
        let registered = CTFontCreateWithName(face.id as CFString, 12, nil)
        guard CTFontCopyPostScriptName(registered) as String == face.id, CTFontGetGlyphCount(registered) > 1 else {
            CTFontManagerUnregisterFontsForURL(file as CFURL, .process, nil)
            try? FileManager.default.removeItem(at: file)
            problem = "这个字体没有可用的字形。"
            return nil
        }
        added.append(Face(id: face.id, title: face.title, file: file))
        version += 1
        return face.id
    }

    func remove(_ face: Face) {
        guard let file = face.file else { return }
        CTFontManagerUnregisterFontsForURL(file as CFURL, .process, nil)
        try? FileManager.default.removeItem(at: file)
        added.removeAll { $0.id == face.id }
        version += 1
    }

    private static func face(_ file: URL) -> Face? {
        guard ["ttf", "otf"].contains(file.pathExtension.lowercased()),
              let found = CTFontManagerCreateFontDescriptorsFromURL(file as CFURL) as? [CTFontDescriptor], found.count == 1,
              let name = CTFontDescriptorCopyAttribute(found[0], kCTFontNameAttribute) as? String, !name.isEmpty else { return nil }
        let title = CTFontDescriptorCopyAttribute(found[0], kCTFontDisplayNameAttribute) as? String
        return Face(id: name, title: title ?? name, file: file)
    }
}

/// Only verbatim article text follows the reading face. Interface labels and personal notes stay in the system face.
private struct PassageFace: ViewModifier {
    @ScaledMetric private var size: CGFloat
    init(size: CGFloat) { _size = ScaledMetric(wrappedValue: size, relativeTo: .body) }

    func body(content: Content) -> some View {
        let shelf = FontShelf.shared
        let _ = shelf.version
        content.font(Font(shelf.font(appearance.style.body, size: size, weight: .regular)))
    }
}

extension View {
    func passageFace(_ size: CGFloat = 17) -> some View { modifier(PassageFace(size: size)) }
}
