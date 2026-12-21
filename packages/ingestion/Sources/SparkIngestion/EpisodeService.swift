import Foundation

/// Transport failures and malformed tracks must never trigger media downloads.
public struct NoCaptionTracks: LocalizedError {
    public let videoDuration: Int?
    public init(videoDuration:Int? = nil) { self.videoDuration = videoDuration }
    public var errorDescription: String? { "平台确认没有字幕。可选择「无字幕时转写」在本机处理。" }
}

public enum EpisodeService {
    public enum Source: String, Codable, Sendable { case youtube, local_asr }
    public struct Transcript: Sendable {
        public let source: Source
        public let text: String
    }

    public static func acquire(_ url: URL, allowAudio: Bool,
        cachedASR: String? = nil,
        subtitles: @Sendable (URL) async throws -> String,
        transcribe: @Sendable (URL) async throws -> String,
        progress: @MainActor @Sendable (String) -> Void
    ) async throws -> Transcript {
        try Task.checkCancellation()
        if allowAudio, let cachedASR, !cachedASR.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
            await progress("复用已核验的本机转写")
            try Task.checkCancellation()
            return Transcript(source:.local_asr,text:cachedASR)
        }
        await progress("正在核对并下载字幕")
        let result: Transcript
        do {
            result = Transcript(source: .youtube, text: try await subtitles(url))
        } catch is NoCaptionTracks where allowAudio {
            try Task.checkCancellation()
            await progress("已确认没有字幕，正在本机转写音轨")
            result = Transcript(source: .local_asr, text: try await transcribe(url))
        }
        try Task.checkCancellation()
        return result
    }

    // Keep all paragraphs in order. Bound requests by UTF-8 size, including CJK.
    public static func chunks(_ paragraphs: [String], budget: Int = 12000) -> [String] {
        var chunks = [String]()
        var text = ""
        for paragraph in paragraphs where !paragraph.isEmpty {
            if !text.isEmpty && text.utf8.count + 1 + paragraph.utf8.count > budget {
                chunks.append(text)
                text = ""
            }
            if !text.isEmpty { text += "\n" }
            text += paragraph
        }
        if !text.isEmpty { chunks.append(text) }
        return chunks
    }

    public static func summarize(_ paragraphs: [String],
        progress: @MainActor @Sendable (String) -> Void,
        generate: (String, Bool) async throws -> String
    ) async throws -> String {
        var fragments = chunks(paragraphs)
        guard !fragments.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        while fragments.count > 1 {
            var notes = [String]()
            for (i, fragment) in fragments.enumerated() {
                try Task.checkCancellation()
                await progress("正在总结第 \(i+1) / \(fragments.count) 段")
                let note = try await generate(fragment, false)
                guard !note.isEmpty, note.utf8.count <= 5000 else { throw CocoaError(.fileReadCorruptFile) }
                notes.append(note)
            }
            fragments = chunks(notes)
        }
        try Task.checkCancellation()
        await progress("正在生成整期中文摘要")
        return try await generate(fragments[0], true)
    }
}
