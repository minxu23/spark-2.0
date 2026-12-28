import Foundation
import SparkIngestion
import Vision

struct ArticleSummaryInput {
    enum Style: Equatable { case article, paper }
    let style: Style
    let text: String
    let images: [String]

    init?(markdown: String, kind: String, paid: Bool = false) {
        if kind == "信息", paid { return nil }
        style = kind == "论文" ? .paper : .article
        let protected = ["信息", "剪藏", "论文"].contains(kind)
        var lines = markdown.replacingOccurrences(of:"\r\n",with:"\n").components(separatedBy:"\n")
        if protected, let first = lines.firstIndex(where:{ !$0.trimmingCharacters(in:.whitespaces).isEmpty }),
           Article.localHeading(lines[first])?.level == 1 {
            lines.remove(at:first)
        }
        if protected {
            let summaries = ["摘要", "小结", "导读"]
            if let start = lines.firstIndex(where:{ Article.localHeading($0).map{ summaries.contains($0.title) } ?? false }),
               let end = lines.indices.dropFirst(start + 1).first(where:{
                   Article.localHeading(lines[$0]).map{ ["原文","正文","补取的网页正文"].contains($0.title) } ?? false
               }) {
                lines.removeSubrange(start...end)
            }
            lines.removeAll {
                $0.range(of:#"^\s*\[(?:原文|阅读原文|查看原文|正文来源|媒体|PDF)\]\("#,
                         options:.regularExpression) != nil
                || $0.range(of:#"^\s*- (?:来源|原文链接|正文取自|作者|发表时间|发布时间|收录时间)[：:]"#,
                            options:.regularExpression) != nil
            }
        }
        if style == .paper, let refs = lines.firstIndex(where:{
            Article.localHeading($0)?.title.range(of:#"(?i)^(?:references|bibliography|参考文献|参考资料)\s*$"#,
                                                   options:.regularExpression) != nil
        }) { lines.removeSubrange(refs...) }
        let body = lines.joined(separator:"\n").trimmingCharacters(in:.whitespacesAndNewlines)
        images = protected ? ArticlePicture.references(in:body).map(\.link) : []
        var source = protected ? ArticlePicture.rewriting(body) { _ in "" } : body
        if protected {
            let paragraphs = source.replacingOccurrences(of:#"\n[ \t]*\n"#,with:"\n\n",options:.regularExpression)
                .components(separatedBy:"\n\n")
            let foreign = paragraphs.contains {
                let line = Self.linkLabels($0).trimmingCharacters(in:.whitespacesAndNewlines)
                return !line.hasPrefix(">") && Double(line.unicodeScalars.filter {
                    $0.isASCII && $0.properties.isAlphabetic
                }.count) > Double(line.unicodeScalars.count) * 0.6
            }
            if foreign {
                source = paragraphs.filter { block in
                    let lines = block.trimmingCharacters(in:.whitespacesAndNewlines).components(separatedBy:"\n")
                    return !(lines.allSatisfy { $0.hasPrefix(">") }
                        && block.range(of:#"[一-鿿]"#,options:.regularExpression) != nil)
                }.joined(separator:"\n\n")
            }
            if kind == "信息", InformationBody.hasPaidMarkdownTail(source,in:markdown,images:images) { return nil }
            source = Self.linkLabels(source)
        }
        text = source.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !text.isEmpty || !images.isEmpty else { return nil }
        if (kind == "信息" || kind == "剪藏"), images.isEmpty, text.unicodeScalars.count < 300 { return nil }
    }

    private static func linkLabels(_ markdown: String) -> String {
        markdown.replacingOccurrences(of:#"(?<!!)\[([^\]\n]*)\]\((?:<[^>\n]+>|[^)\n]*)\)"#,
                                      with:"$1",options:.regularExpression)
    }

    func material(imageText: (String) async throws -> String?) async throws -> EpisodeNotes {
        var evidence = [text]
        for link in Set(images).sorted().prefix(12) {
            try Task.checkCancellation()
            if let recognized = try await imageText(link), !recognized.isEmpty {
                evidence.append("图片中识别的文字：\n" + recognized)
            }
        }
        let notes = EpisodeNotes(evidence.filter{ !$0.isEmpty }.joined(separator:"\n\n"))
        guard !notes.paragraphs.isEmpty else { throw LibraryWriter.Failure("图片里没有可用于摘要的文字，请先保存并核对正文图片。") }
        return notes
    }

    func summarize(_ notes: EpisodeNotes, progress: @MainActor @Sendable (String) -> Void,
                   generate: (String, String) async throws -> String) async throws -> String {
        try await EpisodeService.summarize(notes.paragraphs,progress:progress) { part, final in
            let instruction: String
            switch (style, final) {
            case (.paper, false): instruction = "提取论文片段的研究问题、方法、数据、实验结果和局限，保留数字，不推测缺失内容。用简体中文，限 180 字。"
            case (.paper, true): instruction = "用简体中文写论文导读，依次交代研究问题、方法、关键结果与局限。只使用材料中的证据，限 260 字。"
            case (.article, false): instruction = "用简体中文提取本段观点和证据，保留专名和关键数字，限 180 字。"
            case (.article, true): instruction = "用简体中文写一段不超过 260 字的摘要，交代核心结论与关键证据，忠于原文。"
            }
            return try await generate(instruction,part)
        }
    }

    static func recognize(_ link: String, from path: String, library: LocalLibrary) async throws -> String? {
        guard let path = LibraryAsset.resolve(link,from:path), let asset = library.asset(path),
              asset.mime.hasPrefix("image/") else { return nil }
        return try await Task.detached(priority:.utility) {
            let limit = 8 * 1024 * 1024
            let (handle, _) = try asset.openVerified(limit:Int64(limit))
            defer { try? handle.close() }
            guard let bytes = try handle.read(upToCount:limit + 1), bytes.count <= limit else { return nil as String? }
            let request = VNRecognizeTextRequest()
            request.recognitionLanguages = ["zh-Hans", "en-US"]
            try VNImageRequestHandler(data:bytes,options:[:]).perform([request])
            return request.results?.compactMap { $0.topCandidates(1).first?.string }
                .joined(separator:"\n").prefix(6000).description
        }.value
    }
}
