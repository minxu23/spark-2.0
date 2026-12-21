import Foundation
import Testing
@testable import SparkMac

struct TranscriptEvidenceTests {
    @Test(arguments: ["txt", "srt", "vtt"])
    func roundTrip(ext: String) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let source = folder.appendingPathComponent("库")
        let base = source.appendingPathComponent("播客/访谈")
        let assets = base.appendingPathComponent("attachments")
        let output = folder.appendingPathComponent("备份")
        for dir in [assets, output] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let raw = "00:00:01.230 --> 00:00:02.500\n原话 <script> & 字幕"
        let caption = OfflineCapture.Asset(data: Data(raw.utf8), ext: ext, episodeTranscript: true)
        let file = assets.appendingPathComponent(caption.name)
        try caption.data.write(to: file)
        try Data("private".utf8).write(to: assets.appendingPathComponent("私人.txt"))
        let text = LibraryWriter.document("访谈", kind: "播客", source: "访谈", body: "## 整理稿\n\n观点", transcript: "attachments/" + caption.name)
        #expect(TranscriptEvidence.reference("\u{feff}" + text) == "attachments/" + caption.name)
        #expect(TranscriptEvidence.reference(text.replacingOccurrences(of: "spark_transcript:", with: "spark_transcript: null\nspark_transcript:")) == nil)
        try text.write(to: base.appendingPathComponent("节目.md"), atomically: false, encoding: .utf8)
        let location = try LibraryLocation(source)
        let original = try await LocalLibrary.load(LocalLibrary.scan(location))
        #expect(original.assets.count == 1)
        let item = try #require(original.articles.first)
        #expect(await TranscriptEvidence.read(item, in: original) == raw)
        let backup = try await LibraryBackup.transfer(from: location, to: output, state: Data())
        let copy = try await LibraryBackup.transfer(from: backup.0, to: output)
        let restored = try await LocalLibrary.load(LocalLibrary.scan(copy.0))
        let restoredItem = try #require(restored.articles.first)
        #expect(await TranscriptEvidence.read(restoredItem, in: restored) == raw)
        try Data("替换后的内容".utf8).write(to: file)
        #expect(await TranscriptEvidence.read(item, in: original) == nil)
    }

    @Test func rejectPaths() {
        for path in ["../private.txt","attachments/secret.txt","attachments/../private.srt","/etc/passwd"] {
            #expect(TranscriptEvidence.reference("---\nspark_transcript: \"\(path)\"\n---\n") == nil)
        }
    }
}
