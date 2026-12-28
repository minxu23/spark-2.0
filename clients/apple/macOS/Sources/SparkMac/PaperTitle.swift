import AppKit
import PDFKit

enum PaperTitle {
    // A dot in an arXiv number is not a file extension.
    static func choose(_ embedded: String, text: String, url: URL) -> String {
        let title = embedded.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty { return title }
        let name = url.pathExtension.lowercased() == "pdf" ? url.deletingPathExtension().lastPathComponent : url.lastPathComponent
        return name.isEmpty ? "论文" : name
    }

    static func cover(_ page: PDFPage?) -> String? {
        guard let page, page.string?.prefix(600).contains("arXiv:") == true,
              let content = page.attributedString else { return nil }
        return heading(content)
    }

    static func heading(_ content: NSAttributedString) -> String? {
        let ns = content.string as NSString
        var lines = [(text: String, size: CGFloat)]()
        var start = 0
        while start < min(ns.length, 2500), lines.count < 40 {
            let range = ns.lineRange(for: NSRange(location: start, length: 0))
            start = NSMaxRange(range)
            let text = ns.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, !text.hasPrefix("arXiv:"),
                  let font = content.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont else { continue }
            if ["abstract","摘要"].contains(text.lowercased()) { break }
            lines.append((text, font.pointSize))
        }
        guard lines.count >= 3, let largest = lines.map(\.size).max(),
              largest > lines.map(\.size).sorted()[lines.count / 2] * 1.2,
              let first = lines.firstIndex(where: { $0.size == largest }), first < 10 else { return nil }
        let title = lines[first...].prefix(while: { abs($0.size - largest) < 0.2 }).map(\.text).joined(separator: " ")
        guard (6...240).contains(title.count), !title.contains("@"), !title.contains("://"),
              !title.lowercased().hasPrefix("preprint"), title.filter(\.isLetter).count >= 4 else { return nil }
        return title
    }
}
