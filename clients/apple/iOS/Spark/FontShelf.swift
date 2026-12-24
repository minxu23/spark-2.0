import CoreText
import SparkMobile
import SwiftUI

/// The fonts an article can use: the system's own, two that Apple offers for download, and files the person added.
@Observable final class FontShelf {
    static let shared = FontShelf()

    struct Face: Identifiable, Hashable {
        /// The PostScript name.
        let id: String
        let title: String
        var file: URL?
    }

    static let downloads = [Face(id: "STSongti-SC-Regular", title: "宋体"), Face(id: "STKaitiSC-Regular", title: "楷体")]
    private static let limit = 32 * 1024 * 1024
    private static let folder = URL.applicationSupportDirectory.appending(path: "Fonts")

    private(set) var added = [Face]()
    private(set) var loading = Set<String>()
    private(set) var problem: String?
    private(set) var version = 0

    private init() {
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: nil)) ?? []
        for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            if let face = Self.face(file), CTFontManagerRegisterFontsForURL(file as CFURL, .process, nil) { added.append(face) }
        }
    }

    var faces: [Face] { [Face(id: ReadingStyle.systemFont, title: "苹方（系统）")] + Self.downloads + added }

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
        return result.familyName == font.familyName ? result : font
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
            problem = "没有加入这个字体。请选择 32 MB 以内、没有损坏的 TTF 或 OTF 文件。"
            return nil
        }
        if has(face.id) { return face.id }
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
