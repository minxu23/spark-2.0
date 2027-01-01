import CryptoKit
import Foundation
import SparkIngestion
import SparkMobile

/// Selects the saved article body and retains its location so other sections stay byte-for-byte intact.
struct ArticleTranslationInput {
    let range: Range<String.Index>
    private let pieces: [ArticleTranslation.Piece]
    private let missing: [Int]
    /// The article has translations already, so a name that a model leaves as it is counts as done.
    private let isRepair: Bool

    /// How many paragraphs have no translation yet.
    var count: Int { missing.count }

    struct Unusable: LocalizedError {
        var errorDescription: String? { "模型给的译文不能用，没有写进文章。可以换一个模型再试。" }
    }

    // Keep the original pieces for writeback. Only visible text enters the model request.
    private static func modelText(_ markdown: String) -> String {
        let plain = ArticlePicture.rewriting(markdown) { _ in "" }
            .replacingOccurrences(of:#"(?m)^[ \t]*\[正文来源\]\([^\n]*\)[ \t]*$"#,with:"",options:.regularExpression)
        return ArticleSummaryInput.linkLabels(plain)
            .trimmingCharacters(in:.whitespacesAndNewlines)
    }

    private let revision: Data
    private let session: UUID

    init?(_ content: Substring, isClip: Bool = false, path: String = "", original: String? = nil, session: UUID = UUID()) {
        self.session = session
        var digest = SHA256()
        digest.update(data:Data(path.utf8))
        digest.update(data:Data([0]))
        digest.update(data:Data((original ?? String(content)).utf8))
        revision = Data(digest.finalize())
        let lines = content.split(separator:"\n",omittingEmptySubsequences:false)
        guard let first = lines.first(where:{ !$0.trimmingCharacters(in:.whitespaces).isEmpty }) else { return nil }
        var start = Article.localHeading(String(first))?.level == 1 ? first.endIndex : content.startIndex
        if let section = ArticleSummaryInput.summarySection(lines) {
            start = lines[section.upperBound].endIndex
        }
        let end = content[start...].range(of:#"(?m)^\s*\[(?:原文|阅读原文|查看原文)\]\([^\n]+\)\s*\z"#,
                                           options:.regularExpression)?.lowerBound ?? content.endIndex
        range = start..<end
        let body = String(content[range])
        let source = Self.modelText(ArticleTranslation.original(body))
        let latin = source.unicodeScalars.count { $0.isASCII && $0.properties.isAlphabetic }
        let han = source.unicodeScalars.count { (0x4E00...0x9FFF).contains($0.value) }
        // The translation threshold is independent of the 300-character summary threshold.
        guard isClip || (source.unicodeScalars.count >= 200 && latin > 9 * han) else { return nil }
        let parts = ArticleTranslation.pieces(body)
        let needed = parts.indices.filter { index in
            let part = parts[index]
            guard part.wants else { return false }
            let source = Self.modelText(part.source)
            // Clips include short posts and non-Latin text. Keep the shared paragraph eligibility check.
            if isClip { return !source.isEmpty && ArticleTranslation.missing(source) > 0 }
            // Headings and short paragraphs too, as on the phone.
            return source.unicodeScalars.count { $0.isASCII && $0.properties.isAlphabetic } * 5 > source.unicodeScalars.count * 3
        }
        guard !needed.isEmpty else { return nil }
        pieces = parts
        missing = needed
        isRepair = parts.contains { $0.wants == false && !$0.source.isEmpty }
    }

    // A successful model response may still be followed by a failed atomic write.
    func published(using selected: ModelConnection) async {
        await TranslationRetries.shared.clear(.init(session:session, revision:revision, target:selected))
    }

    func translated(selected: ModelConnection, approval: ModelConnection?,
                    check: @MainActor @Sendable () throws -> Void,
                    progress: @MainActor @Sendable (String) -> Void,
                    send: (@Sendable (String,String) async throws -> String)? = nil) async throws -> String {
        guard selected.podcast, !selected.model.isEmpty,
              selected.provider == .local ? approval == nil : approval == selected else { throw LibraryIssue.changed }
        let sources = missing.map { Self.modelText(pieces[$0].source) }
        guard sources.reduce(0,{ $0 + $1.utf8.count }) <= 600_000,
              sources.allSatisfy({ $0.utf8.count <= 6000 }) else {
            throw LibraryWriter.Failure("待译段落太长，已保留原稿。")
        }
        try Task.checkCancellation()
        try await check()

        func run(_ generate: PodcastEdition.Prompt) async throws -> String {
            let instruction = "逐段完整翻译英文文章为简体中文。保留人名、数字、行内粗体，勿添加链接。返回 JSON 对象，键为原段编号，值为该段译文。编号必须完全一致，不得合并、跳过或调换段落。"
            let lines = try zip(missing,sources).map { index, source in
                let value = try JSONEncoder().encode(source)
                return "\"\(index)\":" + String(decoding:value,as:UTF8.self)
            }
            let batches = EpisodeService.chunks(lines,budget:6000)
            let scope = TranslationRetries.Scope(session:session, revision:revision, target:selected)
            var translations = [Int:String]()
            for (batchIndex,batch) in batches.enumerated() {
                try Task.checkCancellation()
                try await check()
                await progress("正在补中文翻译 \(batchIndex + 1) / \(batches.count)")
                let prompt = "{" + batch.replacingOccurrences(of:"\n",with:",") + "}"
                let key = TranslationRetries.Key(scope:scope, prompt:Data(SHA256.hash(data:Data(prompt.utf8))))
                let cached = await TranslationRetries.shared.lookup(key)
                try await check()
                try Task.checkCancellation()
                let raw: String
                if let cached { raw = cached }
                else { raw = try await generate(instruction,prompt) }
                try Task.checkCancellation()
                try await check()
                let expected = try JSONDecoder().decode([String:String].self,from:Data(prompt.utf8))
                var response = try JSONDecoder().decode([String:String].self,from:Data(raw.utf8))
                // With one paragraph there is nothing to mix up, whatever number the answer gives it.
                if expected.count == 1, response.count == 1, let only = expected.keys.first, let value = response.values.first {
                    response = [only: value]
                }
                guard Set(response.keys) == Set(expected.keys) else { throw Unusable() }
                var isWhole = true
                for (key,value) in response {
                    let line = PodcastEdition.line(value)
                    // One paragraph that cannot be used does not lose the others. It is asked for again next time.
                    guard let index = Int(key), !["==","%%","[^note-","<!--"].contains(where:line.contains),
                          let translation = ArticleTranslation.usable(line,for:pieces[index],settles:isRepair),
                          // A paragraph sent back as it was is no translation. A short one such as a name may stay on a second try.
                          translation.contains(/\p{Han}/) || (isRepair && pieces[index].source.count <= 80) else {
                        isWhole = false
                        continue
                    }
                    translations[index] = translation
                }
                if cached == nil && isWhole { await TranslationRetries.shared.save(raw, for:key) }
            }
            try Task.checkCancellation()
            try await check()
            guard !translations.isEmpty else { throw Unusable() }
            return ArticleTranslation.joined(pieces,translations)
        }

        if let send { return try await run(send) }
        if selected.provider != .local { return try await run(selected.generateJSON) }
        return try await EpisodeNotes(sources.joined(separator:"\n\n"))
            .processLocal(model:selected.model,limit:3000,json:true,operation:run)
    }
}

// Only fully validated batches survive a partial failure. Never persist prompts or replies.
private actor TranslationRetries {
    static let shared = TranslationRetries()
    struct Scope: Equatable, Sendable {
        let session: UUID
        let revision: Data
        let target: ModelConnection
    }
    struct Key: Equatable, Sendable {
        let scope: Scope
        let prompt: Data
    }
    private struct Entry {
        let key: Key
        let reply: String
        let expires: ContinuousClock.Instant
    }
    private var entries = [Entry]()

    func lookup(_ key: Key) -> String? {
        entries.removeAll { $0.expires <= .now }
        return entries.first { $0.key == key }?.reply
    }

    func save(_ reply: String, for key: Key) {
        guard reply.utf8.count <= 64 * 1024 else { return }
        entries.removeAll { $0.key == key || $0.expires <= .now }
        if entries.count >= 128 { entries.removeFirst() }
        entries.append(Entry(key:key, reply:reply, expires:.now.advanced(by:.seconds(900))))
    }

    func clear(_ scope: Scope) {
        entries.removeAll { $0.key.scope == scope }
    }
}
