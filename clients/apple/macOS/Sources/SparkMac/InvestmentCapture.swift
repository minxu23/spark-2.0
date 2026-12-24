import CryptoKit
import Foundation
import PDFKit
import SparkCore

/// Articles, and possibly one selected passage, on their way into a project.
struct InvestmentCapture: Identifiable {
    let id = UUID()
    var articles: [Article]
    var part: Int?
    var quote = ""
    var before = ""
    var after = ""
}

/// One text that can be frozen: a document of an article, or the PDF behind it.
struct InvestmentSource: Identifiable, Hashable {
    let article: String
    let part: Int
    let pdf: Bool
    let label: String
    var id: String { "\(article)|\(part)|\(pdf)" }

    static func all(_ article: Article) -> [Self] {
        article.documents.enumerated().flatMap { index, document -> [Self] in
            let name = article.documents.count == 1 ? "正文" : document.label.isEmpty ? "正文 \(index + 1)" : document.label
            var result: [Self] = []
            if document.markdown.contains(where: { !$0.isWhitespace }) {
                result.append(.init(article: article.id, part: index, pdf: false, label: name))
            }
            if document.pdf != nil { result.append(.init(article: article.id, part: index, pdf: true, label: "PDF 原件（按页引用）")) }
            return result
        }
    }

    @MainActor
    func freeze(_ article: Article, in library: LocalLibrary) async throws -> InvestmentStore.NewMaterial {
        guard article.documents.indices.contains(part) else { throw LibraryIssue.changed }
        let document = article.documents[part]
        let published = article.meta.published.map { InvestmentClock.day(Int($0.timeIntervalSince1970), in: .current) } ?? ""
        let origin = article.meta.episodeURL?.absoluteString ?? ""
        guard pdf else {
            return .init(kind: article.meta.transcriptFor.isEmpty ? "document" : "transcript", resource: document.path, title: article.title,
                         text: InvestmentText(body: document.markdown), origin: origin, published: published)
        }
        guard let path = document.pdf.flatMap({ LibraryAsset.resolve($0, from: document.path) }), let inode = library.assets[path] else {
            throw LibraryWriter.Failure("没有找到这篇资料的 PDF 原件。请刷新资料库后重试。")
        }
        let asset = LibraryAsset(path: path, mime: "application/pdf", location: library.location, inode: inode)
        let (text, digest) = try await Task.detached { try await Self.read(asset) }.value
        guard text.body.contains(where: { !$0.isWhitespace }) else {
            throw LibraryWriter.Failure("这份 PDF 没有文字层，无法按页引用。请在项目里用「手工录入」摘录需要的部分。")
        }
        return .init(kind: "pdf", resource: path, title: article.title, text: text, origin: origin, published: published, file: digest)
    }

    private static func read(_ asset: LibraryAsset) async throws -> (InvestmentText, String) {
        let bytes = try await asset.read()
        guard let document = PDFDocument(data: bytes), !document.isLocked else {
            throw LibraryWriter.Failure("无法读取这份 PDF。")
        }
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        return (InvestmentText(body: pages(document)), digest)
    }

    static func pages(_ document: PDFDocument) -> String {
        (0..<document.pageCount).map { index in
            (document.page(at: index)?.string ?? "").replacingOccurrences(of: "\u{0C}", with: "\n")
        }.joined(separator: "\u{0C}")
    }
}

enum InvestmentPassage {
    /// Finds the frozen paragraph that holds a passage selected on the rendered page. Returns nil unless exactly
    /// one paragraph contains it, because a similar paragraph is not a source.
    static func locate(_ quote: String, before: String = "", after: String = "", in text: InvestmentText) -> InvestmentValue? {
        let wanted = plain(quote)
        guard !wanted.isEmpty else { return nil }
        let paragraphs = text.paragraphs("body")
        let rendered = paragraphs.map(plain)
        var found = rendered.indices.filter { rendered[$0].contains(wanted) }
        if found.count > 1 {
            let context = plain(before) + wanted + plain(after)
            found = found.filter { rendered[$0].contains(context) }
        }
        guard found.count == 1, let index = found.first else { return nil }
        let position: InvestmentValue = ["section": "body", "paragraph": .int(index)]
        let source = paragraphs[index]
        let exact = SparkText.trimECMAScriptWhitespace(quote)
        guard let range = exactly(exact, in: source) ?? around(wanted, in: source) else { return position }
        let scalars = source.unicodeScalars
        let start = scalars.distance(from: scalars.startIndex, to: range.lowerBound)
        return position.setting("start", .int(start)).setting("end", .int(start + scalars.distance(from: range.lowerBound, to: range.upperBound)))
    }

    private static func exactly(_ quote: String, in source: String) -> Range<String.Index>? {
        guard let range = source.range(of: quote), source[range.upperBound...].range(of: quote) == nil else { return nil }
        return range
    }

    /// The part of the stored text that reads as the wanted words, including the Markdown marks between them.
    /// Nil when links or notes make the two differ in more than marks and white space, or when the words occur twice.
    private static func around(_ wanted: String, in source: String) -> Range<String.Index>? {
        var kept: [(character: Character, place: String.Index)] = []
        for line in source.split(separator: "\n") {
            let from = line.prefixMatch(of: lead)?.range.upperBound ?? line.startIndex
            for place in line[from...].indices where !line[place].isWhitespace && !marks.contains(line[place]) { kept.append((line[place], place)) }
        }
        let characters = kept.map(\.character), words = Array(wanted)
        guard characters == Array(plain(source)), !words.isEmpty, words.count <= characters.count else { return nil }
        let starts = (0...(characters.count - words.count)).filter { characters[$0..<($0 + words.count)].elementsEqual(words) }
        guard starts.count == 1, let first = starts.first else { return nil }
        return kept[first].place..<source.index(after: kept[first + words.count - 1].place)
    }

    /// A quotation as it is shown, without the marks for bold text, highlights and code.
    static func shown(_ quote: String) -> String {
        quote.replacing("**", with: "").replacing("==", with: "").replacing("`", with: "")
    }

    private static let marks = Set("*_`#>|~=\\[]")
    private static var lead: Regex<Substring> { /^\s*(?:>\s*)*(?:[-+*]\s+|\d+[.)]\s+)?/ }

    /// Text as it reads on the page, without Markdown marks and white space.
    static func plain(_ source: String) -> String {
        var text = source.replacing(/!?\[([^\]]*)\]\((?:<[^>]*>|[^)]*)\)/) { String($0.output.1) }
        text = text.replacing(/\[\^[^\]]+\]:?/, with: "").replacing(/<\/?[A-Za-z][^>]*>/, with: "")
        text = text.split(separator: "\n").map { $0.replacing(lead, with: "") }.joined()
        return String(SparkText.nfc(text).filter { !$0.isWhitespace && !marks.contains($0) })
    }
}

extension InvestmentStore {
    /// In front of the name of an imported file, where other materials name a document.
    nonisolated static let fileMark = "file:"

    enum Original: Equatable {
        /// The article and part whose text is the same as the frozen copy.
        case same(String, Int)
        case changed(String, Int)
        case missing
        case manual
        /// Read from a file outside the library.
        case file
        /// Kept on a service, which reports whether it changed.
        case service(String)
        /// Someone else put it in, or it is not in this library.
        case unknown

        var note: String {
            switch self {
            case .same: "原文与放入时一致"
            case .changed: "原文已更新。这里显示放入时的版本。"
            case .missing: "原文已移动或删除。这里显示放入时的版本。"
            case .manual: "手工摘录，尚未核对原文"
            case .file: "从文件导入。这里显示导入时的版本。"
            case .service("same"): "原文与放入时一致"
            case .service("changed"): "原文已更新。这里显示放入时的版本。"
            case .service: "原文已移动或删除。这里显示放入时的版本。"
            case .unknown: "这里显示放入时的版本。这台 Mac 的资料库里没有同一版原文，无法核对。"
            }
        }
    }

    /// Compares by content, so a moved original is reported instead of guessed.
    func original(of material: InvestmentMaterial, project: String, in workspace: Workspace) async -> Original {
        guard material.kind != "manual" else { return .manual }
        if let remote = entry(project)?.remote {
            if let state = remote.originals[material.id] { return .service(state) }
            // A text sent from this Mac keeps its title. The content decides whether it is the same.
            for article in workspace.articles where article.title == material.title && material.kind != "pdf" {
                for (index, document) in article.documents.enumerated() where InvestmentText(body: document.markdown).digest == material.digest {
                    return .same(article.id, index)
                }
            }
            return .unknown
        }
        if material.resource.hasPrefix(Self.fileMark) { return .file }
        for article in workspace.articles {
            for (index, document) in article.documents.enumerated() {
                if material.kind == "pdf" {
                    guard let path = document.pdf.flatMap({ LibraryAsset.resolve($0, from: document.path) }), path == material.resource,
                          let library = workspace.local, let inode = library.assets[path] else { continue }
                    let asset = LibraryAsset(path: path, mime: "application/pdf", location: library.location, inode: inode)
                    let digest = await Task.detached {
                        (try? await asset.read()).map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() }
                    }.value
                    return digest == material.file ? .same(article.id, index) : .changed(article.id, index)
                }
                guard document.path == material.resource else { continue }
                return InvestmentText(body: document.markdown).digest == material.digest ? .same(article.id, index) : .changed(article.id, index)
            }
        }
        return .missing
    }
}
