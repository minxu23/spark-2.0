import Foundation

struct ArticleBody {
    enum Status: Equatable {
        case linkOnly, unverified, reviewed

        var label: String {
            switch self {
            case .linkOnly: "仅有链接"
            case .unverified: "已保存内容 · 正文未核实"
            case .reviewed: "已补取正文"
            }
        }
    }

    private static let heading = "## 补取的网页正文"
    let status: Status
    let url: URL?
    private let savedText: String

    init?(article: Article, path: String) {
        guard article.kind == "信息", let document = article.documents.first(where: {$0.path == path}) else {return nil}
        let markdown = document.markdown.replacingOccurrences(of:"\r\n",with:"\n")
        let original = markdown.firstMatch(of: #/(?m)^\h*(?:- 原文链接[：:]\h*<?(https://[^\s>]+)>?|\[(?:原文|阅读原文)\]\(<?(https://[^\s>)]+)>?\))\h*$/#)
        let inlineURL = (original?.1 ?? original?.2).flatMap {URL(string:String($0))}
        let address = article.documents.count == 1 ? (article.meta.episodeURL ?? inlineURL) : inlineURL
        url = address.flatMap {LocalTasks.valid($0) ? $0 : nil}
        savedText = Self.plain(markdown)
        if Self.hasSupplement(markdown) {status = .reviewed}
        else {status = savedText.isEmpty && !Self.hasImage(markdown) && url != nil ? .linkOnly : .unverified}
    }

    func canFetch(into draft: String) -> Bool {
        url != nil && status != .reviewed && !Self.hasSupplement(draft)
    }

    func label(for draft: String) -> String {
        if status != .reviewed && Self.hasSupplement(draft) {return "网页正文已追加到草稿"}
        return status.label
    }

    @MainActor func check(_ page: WebCapture.Page, before draft: String) throws {
        guard let url, WebCapture.allows(page.url,from:url), canFetch(into:draft) else {
            throw LibraryWriter.Failure("请核对稿件与原文来源后再补取。")
        }
        let text = Self.plain(page.markdown)
        guard text.isEmpty ? Self.hasImage(page.markdown) : !savedText.contains(text) else {
            throw LibraryWriter.Failure("网页没有提供比已保存内容更多的可读正文，可能仍是导语。")
        }
    }

    @MainActor func appending(_ page: WebCapture.Page, to draft: String) throws -> String {
        try check(page,before:draft)
        let separator = draft.hasSuffix("\r\n") ? "\r\n" : "\n"
        let section = "\n\n\(Self.heading)\n\n[正文来源](<\(page.url.absoluteString)>)\n\n\(page.markdown)\n"
        return draft + section.replacingOccurrences(of:"\n",with:separator)
    }

    private static func hasSupplement(_ markdown: String) -> Bool {
        let text = markdown.replacingOccurrences(of:"\r\n",with:"\n")
        guard let marker = text.range(of:"\n\(heading)\n\n[正文来源](<https://"),
              let start = text[marker.upperBound...].range(of:">)\n\n") else {return false}
        let body = String(text[start.upperBound...])
        return !plain(body).isEmpty || hasImage(body)
    }

    private static func hasImage(_ markdown: String) -> Bool {
        markdown.firstMatch(of:#/!\[[^\]\n]*\]\(<https://[^>\n]+>\)/#) != nil
    }

    private static func plain(_ markdown: String) -> String {
        let lines = markdown.split(whereSeparator:\.isNewline).filter { line in
            let text = line.trimmingCharacters(in:.whitespaces)
            return Article.localHeading(text) == nil &&
                text.firstMatch(of:#/^- (?:来源|原文链接|正文取自|作者|发表时间|发布时间|收录时间|备注)[：:]/#) == nil &&
                !text.hasPrefix("[^") && !text.hasPrefix("正文还没抓到。")
        }
        return lines.joined(separator:"\n")
            .replacingOccurrences(of:#"!\[[^\]\n]*\]\(<[^>\n]+>\)|\[(?:原文|阅读原文|查看原文|媒体|正文来源)\]\((?:<[^>\n]+>|[^)\n]*)\)"#,with:"",options:.regularExpression)
            .replacingOccurrences(of:#"\]\(<[^>]+>\)|https?://[^\s>]+|&(?:nbsp|amp|lt|gt|quot|#\d+);"#,with:"",options:.regularExpression)
            .lowercased().filter {$0.isLetter || $0.isNumber}
    }
}
