import Foundation
import SparkIngestion

enum EpisodeSupplement: String, CaseIterable, Sendable {
    case summary, translate

    var role: ModelRole { self == .translate ? .translation : .episode }

    var title: String { self == .summary ? "生成摘要" : "翻译成中文" }

    static func available(_ article: Article) -> [Self] {
        guard let draft = try? Manuscript(article) else { return [] }
        return allCases.filter { draft.actions.contains($0) }
    }

    struct Manuscript: Sendable {
        let path: String
        let original: String
        let manuscriptHeading: String?
        let prefix: String
        let suffix: String
        let blocks: [String]
        let indices: [Int]
        let missing: [Int]
        let actions: [EpisodeSupplement]
        let verified: Bool

        init(_ article: Article) throws {
            guard article.kind == "播客", !article.hasNotes, article.excerpts.isEmpty else {
                throw LibraryIssue.changed
            }
            let roles = ["speech", "speech_en", "transcript"]
            let docs = article.documents.filter { roles.contains($0.tab) }
            let modern = article.originals.filter { $0.value.hasPrefix("## 整理稿\n") || $0.value.contains("\n## 整理稿\n") }
            let selected = modern.count == 1 ? modern.first?.key : docs.sorted {
                (roles.firstIndex(of:$0.tab) ?? 3) < (roles.firstIndex(of:$1.tab) ?? 3)
            }.first?.path
            guard modern.count <= 1, let selected, let raw = article.originals[selected],
                  selected.hasSuffix(".md"), !raw.contains("=="), !raw.contains("%%"),
                  !raw.contains("[^note-"), !raw.contains("<!--"), !raw.contains("\r") else { throw LibraryIssue.changed }
            path = selected
            original = raw
            var start = raw.startIndex
            if raw.hasPrefix("---\n") {
                guard let end = raw.range(of:"\n---\n") else { throw LibraryIssue.changed }
                start = end.upperBound
            }
            let metadata = raw[..<start].components(separatedBy:"\n")
            let headings = ["## 整理稿", "## 英文整理稿", "## 原文", "## 文字记录", "## 完整文字记录"]
            let lines = raw[start...].split(separator:"\n",omittingEmptySubsequences:false)
            let boundaries = lines.filter { headings.contains(String($0)) }
            guard boundaries.count <= 1 else { throw LibraryIssue.changed }
            manuscriptHeading = boundaries.first.map(String.init)
            if let heading = boundaries.first {
                start = heading.endIndex
            } else {
                // Only a document title may precede an unsectioned legacy transcript.
                // A section such as "## 小结" owns its body until another explicit boundary.
                guard docs.contains(where:{ $0.path == selected }) else { throw LibraryIssue.changed }
                if let title = lines.first(where:{ !$0.isEmpty }), title.hasPrefix("# ") {
                    start = title.endIndex
                }
            }
            let body = raw[start...].drop(while: \.isNewline)
            let content = String(body).trimmingCharacters(in:.newlines)
            prefix = String(raw[..<body.startIndex])
            suffix = String(body.dropFirst(content.count))
            let parts = content.components(separatedBy:"\n\n")
            var source = [Int]()
            var needed = [Int]()
            for (i, part) in parts.enumerated() {
                guard !part.contains("\n"), !part.trimmingCharacters(in:.whitespaces).isEmpty,
                      !part.hasPrefix("#"), part != "---", !part.hasPrefix("![") else { throw LibraryIssue.changed }
                if part.hasPrefix(">") {
                    guard part.hasPrefix("> "), source.last == i-1, part.count > 2 else { throw LibraryIssue.changed }
                    continue
                }
                source.append(i)
                if (i+1 == parts.count || !parts[i+1].hasPrefix(">")), try PodcastEdition(body:part).english {
                    needed.append(i)
                }
            }
            guard !source.isEmpty else { throw LibraryIssue.changed }
            indices = source
            missing = needed
            blocks = parts
            let digest = LibraryWriter.hash(source.map { parts[$0] }.joined(separator:"\n\n"))
            let header = raw[..<start].components(separatedBy:"\n")
            guard header.filter({ $0 == "## 整理稿" }).count <= 1,
                  !header.contains("## 读后感") else { throw LibraryIssue.changed }
            verified = metadata.filter { $0.hasPrefix("spark_transcript_sha256:") } == ["spark_transcript_sha256: " + digest]
                && metadata.contains("spark_subtitles: true")
            // Pending YouTube imports seed tldr from the first extract. Only that
            // exact seed is disposable. Never overwrite a stored field during rendering.
            var seed: String?
            if metadata.contains("spark_summary: pending"),
               let marker = header.firstIndex(of:"## 内容摘要（原文摘录）"),
               let first = header.dropFirst(marker+1).first(where:{ !$0.isEmpty }), first.hasPrefix("- ") {
                seed = String(first.dropFirst(2).prefix(280))
            }
            let stored = metadata.filter { $0.hasPrefix("tldr:") }.contains { field in
                let value = field.dropFirst(5).trimmingCharacters(in:.whitespaces)
                let decoded = (try? JSONDecoder().decode(String.self,from:Data(value.utf8))) ?? value
                return !decoded.trimmingCharacters(in:.whitespaces).isEmpty && decoded != seed
            }
            let summary = stored || article.documents.contains { $0.tab == "note" || $0.label == "小结" }
                || header.contains { $0.hasPrefix("## 单集小结") || $0.hasPrefix("## 小结") || $0.hasPrefix("## 节目总结") || $0.hasPrefix("## 摘要")
                    || ($0.hasPrefix("## 内容摘要") && $0 != "## 内容摘要（原文摘录）")
                    || $0 == "spark_summary: complete" }
            actions = (summary ? [] : [.summary]) + (needed.isEmpty ? [] : [.translate])
        }

        func render(_ action: EpisodeSupplement, local: Bool = false, progress: PodcastEdition.Progress,
                    using generate: PodcastEdition.Prompt) async throws -> String {
            guard actions.contains(action) else { throw LibraryIssue.changed }
            var output = blocks
            var head = prefix
            switch action {
            case .translate:
                let edition = try PodcastEdition(body:missing.map { blocks[$0] }.joined(separator:"\n\n"))
                let lines = try await edition.translations(store:nil,progress:progress,using:generate)
                guard lines.count == missing.count else { throw LibraryIssue.changed }
                for (i,line) in zip(missing,lines) { output[i] += "\n\n> " + line }
            case .summary:
                var fields = ["## 单集小结"]
                if local {
                    // Same chunking and local transport as EpisodeNotes.localSummary.
                    let summary = try await EpisodeService.summarize(indices.map { blocks[$0] },progress:progress) { part, final in
                        let task = final ? "用简体中文写一段整期摘要" : "用简体中文提取本段要点"
                        let instruction = task + "，限180字。仅依据材料，保留专名和数字。新闻只写事实，不虚构嘉宾、观点、分歧或预测。仅返回纯文本。"
                        let text = PodcastEdition.line(try await generate(instruction,part))
                        guard PodcastEdition.chinese(text), text.count <= 500, !text.hasPrefix("#"),
                              !text.hasPrefix("{"), !text.contains("=="), !text.contains("<!--") else {
                            throw LibraryWriter.Failure("未生成有效中文摘要，已保留原稿。")
                        }
                        return text
                    }
                    fields.append(summary)
                } else {
                    let edition = try PodcastEdition(body:indices.map { blocks[$0] }.joined(separator:"\n\n"))
                    let (overview, sections) = try await edition.recap(progress:progress,using:generate)
                    let line = PodcastEdition.line
                    func bullets(_ values:[String]) -> String {
                        values.map { "- " + line($0) }.joined(separator:"\n")
                    }
                    fields += ["**" + line(overview.tldr) + "**", "### 本期要点", bullets(overview.points)]
                    for section in sections {
                        fields += ["#### " + line(section.title), bullets(section.points)]
                    }
                    fields += ["### 观点与分歧", bullets(overview.views)]
                    if let predictions = overview.predictions, !predictions.isEmpty {
                        fields += ["### 预测与判断", bullets(predictions)]
                    }
                }
                head = head.replacingOccurrences(of:"\nspark_summary: pending\n",with:"\nspark_summary: complete\n")
                    .replacingOccurrences(of:"\n## 内容摘要（原文摘录）\n",with:"\n## 原文摘录\n")
                let insertion = head.split(separator:"\n",omittingEmptySubsequences:false)
                    .first { $0 == "## 原文摘录" || String($0) == manuscriptHeading }?.startIndex ?? head.endIndex
                head.insert(contentsOf:fields.joined(separator:"\n\n") + "\n\n",at:insertion)
                if manuscriptHeading == nil { head += "## 整理稿\n\n" }
            }
            return head + output.joined(separator:"\n\n") + suffix
        }

        func updated(_ action: EpisodeSupplement, target: ModelConnection, approval: ModelConnection?,
                     progress: @escaping PodcastEdition.Progress,
                     check: @escaping @MainActor @Sendable () throws -> Void,
                     prompt: (@Sendable (String,String) async throws -> String)? = nil) async throws -> String {
            guard target.podcast, !target.model.isEmpty,
                  target.provider == .local ? approval == nil : approval == target && verified else {
                throw LibraryWriter.Failure("请核对字幕原文和节目模型，云端处理需重新确认。")
            }
            func run(_ send: PodcastEdition.Prompt) async throws -> String {
                try await render(action,local:target.provider == .local,progress:progress) { instruction, part in
                    try Task.checkCancellation()
                    try await check()
                    return try await send(instruction,part)
                }
            }
            if let prompt { return try await run(prompt) }
            if target.provider != .local { return try await run(target.generateJSON) }
            return try await EpisodeNotes(indices.map { blocks[$0] }.joined(separator:"\n\n"))
                .processLocal(model:target.model,limit:action == .summary ? 600 : 3000,json:action == .translate,operation:run)
        }
    }
}

extension LibraryJobs {
    func supplement(_ action: EpisodeSupplement, article: Article, workspace: Workspace,
                    approvedCloud: ModelConnection? = nil) {
        guard !busy, let library = workspace.local, accepts(library.location) else { return }
        let target = self.target(action.role)
        busy = true
        importProgress = "正在核对整理稿"
        importSummary = ""
        task = tracked(action.title, article.title) { note in
            defer { busy = false; importProgress = ""; task = nil }
            do {
                let draft = try EpisodeSupplement.Manuscript(article)
                let check: @MainActor @Sendable () throws -> Void = { [self] in
                    try Task.checkCancellation()
                    guard self.target(action.role) == target,
                          try LibraryWriter.latest(library.location,path:draft.path).utf8.elementsEqual(draft.original.utf8), workspace.local?.location == library.location,
                          workspace.local?.articles.contains(where:{
                              $0.id == article.id && $0.originals[draft.path]?.utf8.elementsEqual(draft.original.utf8) == true
                          }) == true else { throw LibraryIssue.changed }
                    try checkPodcastWrite(workspace,location:library.location,path:draft.path)
                }
                try check()
                guard try LibraryWriter.latest(library.location,path:draft.path).utf8.elementsEqual(draft.original.utf8)
                else { throw LibraryWriter.Conflict() }
                let text = try await draft.updated(action,target:target,approval:approvedCloud,
                    progress:{ [self] in importProgress = $0 },check:check)
                try check()
                try LibraryWriter.write(library.location,path:draft.path,text:text,expected:draft.original,
                                        beforePublish:{ try check() })
                importSummary = "已完成" + action.title
                let fresh = try await LocalLibrary.load(LocalLibrary.scan(library.location),replacing:library)
                if workspace.jobs === self, workspace.local?.location == library.location { workspace.reload(fresh,editedPath:draft.path) }
            } catch {
                importSummary = Task.isCancelled ? "已取消" : EpisodeWriter.summaryFailure(error)
                note.failure = importSummary
            }
        }
    }
}
