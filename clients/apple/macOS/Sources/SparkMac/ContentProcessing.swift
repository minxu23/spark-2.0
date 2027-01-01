import Foundation
import SparkIngestion
import SparkMobile

struct ContentProcessing {
    struct Reply: Decodable { let text: String }

    static func cloudText(_ target: ModelConnection, approval: ModelConnection?,
                          instruction: String, part: String,
                          check: @MainActor @Sendable () throws -> Void,
                          send: (@Sendable (String,String) async throws -> String)? = nil) async throws -> String {
        guard target == approval, target.provider != .local, target.podcast, !target.model.isEmpty else {
            throw LibraryWriter.Failure("模型已变化，请重新确认。")
        }
        try Task.checkCancellation()
        try await check()
        let prompt = instruction + #" 返回 {"text":"结果"}。"#
        let raw: String
        if let send { raw = try await send(prompt,part) }
        else { raw = try await target.generateJSON(prompt,part) }
        try Task.checkCancellation()
        try await check()
        let text = try JSONDecoder().decode(Reply.self,from:Data(raw.utf8)).text
            .split(whereSeparator: \.isWhitespace).joined(separator:" ")
        guard !text.isEmpty else { throw LibraryIssue.noReadableFiles }
        return text
    }

    static func summarize(_ notes: EpisodeNotes, target: ModelConnection, approval: ModelConnection?,
                          progress: @MainActor @Sendable (String) -> Void,
                          check: @MainActor @Sendable () throws -> Void) async throws -> String {
        func instruction(_ final: Bool) -> String {
            final ? "用简体中文写一段不超过 260 字的摘要，交代核心结论、方法、关键证据及局限，忠于原文。" :
                "用简体中文提取本段观点和证据，保留专名和关键数字，限 180 字。"
        }
        if target.provider == .local {
            guard approval == nil else { throw LibraryIssue.changed }
            return try await notes.processLocal(model:target.model) { generate in
                try await EpisodeService.summarize(notes.paragraphs,progress:progress) { part,final in
                    try await check()
                    return try await generate(instruction(final),part)
                }
            }
        }
        return try await EpisodeService.summarize(notes.paragraphs,progress:progress) { part,final in
            try await cloudText(target,approval:approval,instruction:instruction(final),part:part,check:check)
        }
    }

    struct Document {
        let path: String
        let original: String
        let body: String
        private let fields: [String]
        private let newline: String
        private let header: String
        private let hasQuotedSummary: Bool
        var paidPreview: Bool { fields.contains(where: { $0.range(of:#"^paid:\s*true\s*$"#,options:[.regularExpression,.caseInsensitive]) != nil }) }

        func summaryInput(kind: String) -> ArticleSummaryInput? {
            guard !hasQuotedSummary else { return nil }
            if kind == "信息", let supplement = ArticleBody.supplementedText(body) {
                return ArticleSummaryInput(markdown:supplement,kind:kind)
            }
            return ArticleSummaryInput(markdown:body,kind:kind,paid:paidPreview)
        }

        func translationInput(kind: String, session: UUID = UUID()) -> ArticleTranslationInput? {
            guard kind == "信息" || kind == "剪藏" else { return nil }
            let content = kind == "信息" ? ArticleBody.supplementedContent(body) ?? body[...] : body[...]
            if kind == "剪藏", clipText == nil { return nil }
            return ArticleTranslationInput(content, isClip: kind == "剪藏", path: path, original: original, session: session)
        }

        init(path: String, original: String) throws {
            let normalized = original.replacingOccurrences(of:"\r\n",with:"\n")
            let newline = original.utf8.contains(13) ? "\r\n" : "\n"
            guard path.hasSuffix(".md"),
                  normalized.replacingOccurrences(of:"\n",with:newline).utf8.elementsEqual(original.utf8),
                  !normalized.utf8.contains(13), !original.hasPrefix("\u{FEFF}"), !original.contains("%%"),
                  !original.contains("<!--"), !original.contains("[^note-"), !original.contains("==") else {
                throw LibraryIssue.changed
            }
            self.path = path
            self.original = original
            self.newline = newline
            if normalized.hasPrefix("---\n") {
                guard let end = normalized.range(of:"\n---\n") else { throw LibraryIssue.changed }
                let metadata = String(normalized[..<end.lowerBound].dropFirst(4))
                fields = metadata.isEmpty ? [] : metadata.components(separatedBy:"\n")
                header = String(normalized[..<end.upperBound])
                body = String(normalized[end.upperBound...])
            } else {
                fields = []
                header = ""
                body = normalized
            }
            // Translation preserves a single-quoted scalar verbatim. Never rewrite it.
            var quoted = false
            for (index, field) in fields.enumerated() where field.hasPrefix("tldr:") {
                let value = field.dropFirst(5).trimmingCharacters(in:.whitespaces)
                quoted = value.hasPrefix("'")
                guard !value.isEmpty, !value.hasPrefix("&"),
                      !quoted || value.range(of:#"^'(?:[^']|'')*'$"#,options:.regularExpression) != nil,
                      !value.hasPrefix("*"), !value.hasPrefix("["), !value.hasPrefix("{"),
                      !value.hasPrefix("#"),
                      !value.hasPrefix("\"") || (try? JSONDecoder().decode(String.self,from:Data(value.utf8))) != nil,
                      fields.dropFirst(index + 1).first(where:{ !$0.isEmpty })?.first?.isWhitespace != true
                else { throw LibraryIssue.changed }
            }
            hasQuotedSummary = quoted
            let summaries = fields.filter { $0.hasPrefix("tldr:") }
            guard summaries.count <= 1, !fields.contains("spark_summary: pending"),
                  !fields.contains(where: { $0.hasPrefix("spark_subtitles:") }),
                  body.split(separator:"\n").contains(where:{ !$0.hasPrefix("#") && !$0.trimmingCharacters(in:.whitespaces).isEmpty }),
                  summaries.allSatisfy({ !$0.contains("|") && !$0.contains(">") && $0 != "tldr:" })
            else { throw LibraryIssue.changed }
        }

        init(_ article: Article) throws {
            guard article.processingKind != "播客", !article.hasNotes, article.excerpts.isEmpty,
                  article.legacyEntry == nil, article.originals.count == 1, let item = article.originals.first
            else { throw LibraryIssue.changed }
            try self.init(path:item.key,original:item.value)
        }

        /// Keep front matter and the document title verbatim. Do not send the user's notes to a model.
        var clipText: String? {
            var text = body[...]
            if let first = text.firstIndex(where: { !$0.isWhitespace }), text[first...].hasPrefix("# ") {
                guard let end = text[first...].firstIndex(of: "\n") else { return nil }
                text = text[end...]
            }
            guard !text.contains("\n## 读后感"), !text.contains("\n## 我的笔记") else { return nil }
            return String(text)
        }

        func updated(_ summary: String) throws -> String {
            guard !hasQuotedSummary else { throw LibraryIssue.changed }
            let line = summary.split(whereSeparator:\.isWhitespace).joined(separator:" ")
            guard !line.isEmpty else { throw LibraryIssue.noReadableFiles }
            let value = "tldr: " + String(decoding:try JSONEncoder().encode(String(line.prefix(280))),as:UTF8.self)
            var header = fields
            if let i = header.firstIndex(where:{ $0.hasPrefix("tldr:") }) { header[i] = value }
            else { header.append(value) }
            return ("---\n" + header.joined(separator:"\n") + "\n---\n" + body)
                .replacingOccurrences(of:"\n",with:newline)
        }

        func withTranslation(_ translation: String, range: Range<String.Index>) -> String {
            var translated = body
            translated.replaceSubrange(range,with:translation)
            return (header + translated).replacingOccurrences(of:"\n",with:newline)
        }
    }
}

extension LibraryJobs {
    func processArticle(_ action: EpisodeSupplement, article: Article, workspace: Workspace, approval: ModelConnection?,
                        send: (@Sendable (String,String) async throws -> String)? = nil) {
        guard !busy, let library = workspace.local, accepts(library.location) else { return }
        let role: ModelRole = action == .summary ? .quality : .translation
        let selected = target(role)
        busy = true
        task = Task {
            defer { busy = false; importProgress = ""; task = nil }
            do {
                let doc = try ContentProcessing.Document(article)
                let check: @MainActor @Sendable () throws -> Void = { [self] in
                    try Task.checkCancellation()
                    guard target(role) == selected, workspace.local?.generation == library.generation,
                          try LibraryWriter.latest(library.location,path:doc.path).utf8.elementsEqual(doc.original.utf8)
                    else { throw LibraryIssue.changed }
                    try checkPodcastWrite(workspace,location:library.location,path:doc.path)
                }
                try check()
                let updated: String
                var translatedInput: ArticleTranslationInput?
                switch action {
                case .summary:
                    guard let input = doc.summaryInput(kind:article.processingKind) else {
                        importSummary = "正文不足或只有订阅导语，已跳过摘要。"
                        return
                    }
                    let summary = try await ContentProcessing.articleSummary(input, doc:doc, library:library,
                        selected:selected, approval:approval, check:check) { [self] in importProgress = $0 }
                    updated = try doc.updated(summary)
                case .translate:
                    guard let input = doc.translationInput(kind:article.processingKind,session:library.generation) else {
                        importSummary = "没有要翻译的段落。"
                        return
                    }
                    let translation = try await input.translated(selected:selected,approval:approval,check:check,
                        progress:{ [self] in importProgress = $0 },send:send)
                    translatedInput = input
                    updated = doc.withTranslation(translation,range:input.range)
                }
                try check()
                try LibraryWriter.write(library.location,path:doc.path,text:updated,expected:doc.original,
                    beforePublish:{ try check() })
                await translatedInput?.published(using:selected)
                let left = translatedInput == nil ? 0 : (try? ContentProcessing.Document(path:doc.path,original:updated))?
                    .translationInput(kind:article.processingKind)?.count ?? 0
                importSummary = action == .summary ? "已重写摘要" : left == 0 ? "已补中文翻译"
                    : "已补中文翻译，还有\(left)段没有译出，可以再点一次翻译。"
                let fresh = try await LocalLibrary.load(LocalLibrary.scan(library.location),replacing:library)
                if workspace.jobs === self, workspace.local?.generation == library.generation { workspace.reload(fresh,editedPath:doc.path) }
            } catch let error as ArticleSummaryInput.NoImageText {
                importSummary = error.localizedDescription
            } catch let error as ArticleTranslationInput.Unusable {
                importSummary = error.localizedDescription
            } catch {
                let name = action == .summary ? "重写摘要" : "补中文翻译"
                importSummary = Task.isCancelled ? "已取消" : "\(name)失败，请检查模型、资料或批注是否变化。"
            }
        }
    }
}

extension ContentProcessing {
    static func articleSummary(_ input: ArticleSummaryInput, doc: Document, library: LocalLibrary,
                               selected: ModelConnection, approval: ModelConnection?,
                               check: @MainActor @Sendable () throws -> Void,
                               progress: @MainActor @Sendable (String) -> Void) async throws -> String {
        let notes = try await input.material { link in
            try await check()
            return try await ArticleSummaryInput.recognize(link,from:doc.path,library:library)
        }
        let summary: String
        if selected.provider == .local {
            guard approval == nil else { throw LibraryIssue.changed }
            try await check()
            summary = try await notes.processLocal(model:selected.model) { generate in
                try await input.summarize(notes,progress:progress) { instruction, part in
                    try await check()
                    return try await generate(instruction,part)
                }
            }
        } else {
            summary = try await input.summarize(notes,progress:progress) { instruction, part in
                try await ContentProcessing.cloudText(selected,approval:approval,instruction:instruction,part:part,check:check)
            }
        }
        return summary
    }
}
