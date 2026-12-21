import CryptoKit
import Foundation
import Testing
@testable import SparkMac

struct TranscriptionNamingTests {
    private let sparkRelativePath = "播客/合成 音轨.wav"
    private var mediaPath: String { "Spark/" + sparkRelativePath }
    private let audio = Data(repeating: 1, count: 1_048_580)
    private let mtime = Date(timeIntervalSince1970: 1_700_000_000)

    private func fixture() async throws -> (LocalLibrary, URL, LibraryAsset, String) {
        let root = try LibraryLocation(WorkflowTests().root())
        let notePath = "Spark/播客/测试节目.md"
        let note = "---\naudio_file: 合成 音轨.wav\ntitle: 测试节目\nkind: 播客\n---\n\n# 测试节目\n\n合成说明"
        try LibraryWriter.write(root,path:notePath,text:note)
        let media = root.folder.appendingPathComponent(mediaPath)
        try audio.write(to:media)
        try FileManager.default.setAttributes([.modificationDate:mtime], ofItemAtPath:media.path)
        let library = try await LocalLibrary.load(LocalLibrary.scan(root))
        let asset = try #require(library.asset(mediaPath))
        return (library,media,asset,mediaPath + String(audio.count) + String(mtime.timeIntervalSince1970))
    }

    private func digest(_ data: Data) -> String {
        SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined()
    }

    private func name(_ data: Data, path: String, version: String = "audio-v2") -> String {
        let identity = LibraryWriter.hash(version + "\n" + digest(data) + "\n" + SpeakerMode.plain.rawValue + "\n" + path)
        return "合成 音轨 - " + identity + ".md"
    }

    private func replaceAudio(_ media: URL, atomically: Bool) throws -> Data {
        var replacement = audio
        replacement[replacement.count - 1] = 2  // Changes only the last streaming chunk.
        try replacement.write(to:media, options:atomically ? .atomic : [])
        try FileManager.default.setAttributes([.modificationDate:mtime], ofItemAtPath:media.path)
        let attributes = try URL(fileURLWithPath:media.path).resourceValues(forKeys:[.fileSizeKey,.contentModificationDateKey])
        #expect(attributes.fileSize == audio.count)
        #expect(attributes.contentModificationDate == mtime)
        return replacement
    }

    private struct UnexpectedRecognition: Error {}

    @Test func readableFileStaysInTranscriptionFolderAndAttachesOnReload() async throws {
        let (library,media,asset,_) = try await fixture()
        let path = library.prefix + "转写/" + name(audio, path:sparkRelativePath)
        let written = try await Transcription.transcribe(media,library:library,asset:asset,recognize:{ file, mode in
            #expect(mode == .plain)
            #expect(file != media)
            let bytes = try Data(contentsOf:file)
            #expect(bytes == audio)
            return "合成转写正文"
        })
        #expect(written)
        let text = try LibraryWriter.latest(library.location,path:path)
        let key = sparkRelativePath + String(audio.count) + String(mtime.timeIntervalSince1970)
        #expect(text.contains("\ntranscript_for: " + LibraryWriter.hash(key) + "\n"))
        let reopened = try await LocalLibrary.load(LocalLibrary.scan(library.location))
        let episode = try #require(reopened.articles.first { $0.title == "测试节目" })
        #expect(episode.documents.contains { $0.tab == "transcript" && $0.path == path })
        #expect(episode.sections.joined().contains("合成转写正文"))
        #expect(TranscriptEvidence.reference(text) == "attachments/" + LibraryWriter.hash("合成转写正文") + ".spark.txt")
        #expect(await TranscriptEvidence.read(episode,in:reopened) == "合成转写正文")
        let mainPath = "Spark/播客/测试节目.md"
        #expect(try LibraryWriter.latest(library.location,path:mainPath) == library.articles.first?.originals[mainPath])
        #expect(try await Transcription.scan(reopened,recognize:{ _,_ in throw UnexpectedRecognition() }) == 0)
    }

    @Test func legacyCopiesDeduplicateEachModeEvenWithAStaleIndex() async throws {
        let (library,media,asset,key) = try await fixture()
        let folder = library.prefix + "转写/"
        let plain = folder + LibraryWriter.hash(key) + ".md"
        let channels = folder + LibraryWriter.readableMarkdownName("合成 音轨", identity:LibraryWriter.hash(key + SpeakerMode.channels.rawValue))
        try LibraryWriter.write(library.location,path:plain,text:"旧版普通转写")
        let duplicate = try await Transcription.transcribe(media,library:library,asset:asset,
                                                          recognize:{ _,_ in throw UnexpectedRecognition() })
        #expect(!duplicate)

        // The old client can finish a different mode while recognition is already running.
        let written = try await Transcription.transcribe(media,library:library,asset:asset,mode:.channels,
                                                        recognize:{ _,mode in
            #expect(mode == .channels)
            try LibraryWriter.write(library.location,path:channels,text:"旧版双声道转写")
            return "并发转写结果"
        })
        #expect(!written)
        let directory = library.location.folder.appendingPathComponent(folder)
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath:directory.path)) ==
                Set([(plain as NSString).lastPathComponent,(channels as NSString).lastPathComponent]))
        #expect(try LibraryWriter.latest(library.location,path:plain) == "旧版普通转写")
        #expect(try LibraryWriter.latest(library.location,path:channels) == "旧版双声道转写")
    }

    @Test(arguments: [false, true])
    func scanTranscribesReplacementWithIdenticalMetadata(legacy: Bool) async throws {
        let (library,media,_,key) = try await fixture()
        let folder = library.prefix + "转写/"
        let oldPath = folder + (legacy ? LibraryWriter.hash(key) + ".md" : name(audio,path:sparkRelativePath))
        if legacy {
            try LibraryWriter.write(library.location,path:oldPath,
                                    text:"---\ntranscript_for: \(LibraryWriter.hash(key))\n---\n\n旧版文字")
        } else {
            #expect(try await Transcription.scan(library,recognize:{ _,_ in "旧版文字" }) == 1)
        }
        let old = try LibraryWriter.latest(library.location,path:oldPath)
        let beforeReplacement = try await LocalLibrary.load(LocalLibrary.scan(library.location))
        let originalEpisode = try #require(beforeReplacement.articles.first { $0.title == "测试节目" })
        #expect(originalEpisode.documents.contains { $0.tab == "transcript" && $0.path == oldPath })

        let replacement = try replaceAudio(media,atomically:!legacy)
        let reopened = try await LocalLibrary.load(LocalLibrary.scan(library.location))
        let episode = try #require(reopened.articles.first { $0.title == "测试节目" })
        #expect(!episode.documents.contains { $0.tab == "transcript" })
        #expect(reopened.articles.contains { $0.documents.first?.path == oldPath })

        let added = try await Transcription.scan(reopened,recognize:{ copy,_ in
            let bytes = try Data(contentsOf:copy)
            #expect(bytes == replacement)
            return "新版文字"
        })
        #expect(added == 1)
        #expect(try LibraryWriter.latest(library.location,path:oldPath) == old)
        let newPath = folder + name(replacement,path:sparkRelativePath)
        #expect(try LibraryWriter.latest(library.location,path:newPath).contains("新版文字"))
        let updated = try await LocalLibrary.load(LocalLibrary.scan(library.location))
        let updatedEpisode = try #require(updated.articles.first { $0.title == "测试节目" })
        #expect(updatedEpisode.documents.contains { $0.tab == "transcript" && $0.path == newPath })
        #expect(try await Transcription.scan(updated,recognize:{ _,_ in throw UnexpectedRecognition() }) == 0)
    }

    @Test func directImportRejectsAnAudioChangeDuringRecognition() async throws {
        let (library,media,_,_) = try await fixture()
        let recognize: @Sendable (URL, SpeakerMode) async throws -> String = { copy,_ in
            let before = try Data(contentsOf:copy)
            #expect(before == audio)
            _ = try replaceAudio(media,atomically:false)
            let after = try Data(contentsOf:copy)
            #expect(after == audio)
            return "过时结果"
        }
        await #expect(throws: LibraryIssue.self) {
            try await Transcription.transcribe(media,library:library,recognize:recognize)
        }
        #expect(!FileManager.default.fileExists(atPath:library.location.folder.appendingPathComponent(library.prefix + "转写").path))
        #expect(try await Transcription.transcribe(media,library:library,recognize:{ _,_ in "重试结果" }))
        #expect(!(try await Transcription.transcribe(media,library:library,recognize:{ _,_ in throw UnexpectedRecognition() })))
    }

    @Test func metadataChangeStillBindsTheSameAudioContent() async throws {
        let (library,media,_,_) = try await fixture()
        #expect(try await Transcription.scan(library,recognize:{ _,_ in "原音频转写" }) == 1)
        try FileManager.default.setAttributes([.modificationDate:mtime.addingTimeInterval(1)],ofItemAtPath:media.path)
        let reopened = try await LocalLibrary.load(LocalLibrary.scan(library.location))
        let episode = try #require(reopened.articles.first { $0.title == "测试节目" })
        let path = library.prefix + "转写/" + name(audio,path:sparkRelativePath)
        #expect(episode.documents.contains { $0.tab == "transcript" && $0.path == path })
        #expect(try await Transcription.scan(reopened,recognize:{ _,_ in throw UnexpectedRecognition() }) == 0)
    }

    enum TranscriptFormat: String, CaseIterable {
        case current, previousFingerprint, metadataOnly
    }

    @Test(arguments: [false, true], TranscriptFormat.allCases)
    func reopensFromEitherRootWithoutRepeatingRecognition(directFirst: Bool, format: TranscriptFormat) async throws {
        let (parent,_,_,_) = try await fixture()
        let direct = try LibraryLocation(parent.location.folder.appendingPathComponent("Spark", isDirectory:true))
        let from = directFirst ? direct : parent.location
        let to = directFirst ? parent.location : direct
        let initial = try await LocalLibrary.load(LocalLibrary.scan(from))
        let initialPath = initial.prefix + sparkRelativePath
        #expect(initial.prefix == (directFirst ? "" : "Spark/"))
        let key = initialPath + String(audio.count) + String(mtime.timeIntervalSince1970)
        let reference = LibraryWriter.hash(key)
        let filename: String
        switch format {
        case .current:
            filename = name(audio,path:sparkRelativePath)
            #expect(try await Transcription.scan(initial,recognize:{ _,_ in "跨根目录的转写" }) == 1)
        case .previousFingerprint:
            filename = name(audio,path:initialPath,version:"audio-v1")
            let text = "---\ntranscript_for: \(reference)\ntranscript_audio_path: \(LibraryWriter.hash(initialPath))\n"
                + "transcript_audio_sha256: \(digest(audio))\n---\n\n跨根目录的转写"
            try LibraryWriter.write(from,path:initial.prefix + "转写/" + filename,text:text)
        case .metadataOnly:
            filename = reference + ".md"
            let text = "---\ntranscript_for: \(reference)\n---\n\n跨根目录的转写"
            try LibraryWriter.write(from,path:initial.prefix + "转写/" + filename,text:text)
        }
        let original = try LibraryWriter.latest(from,path:initial.prefix + "转写/" + filename)
        for root in [to, from] {
            let reopened = try await LocalLibrary.load(LocalLibrary.scan(root))
            let path = reopened.prefix + "转写/" + filename
            let episode = try #require(reopened.articles.first { $0.title == "测试节目" })
            #expect(episode.documents.contains { $0.tab == "transcript" && $0.path == path })
            #expect(episode.sections.joined().contains("跨根目录的转写"))
            #expect(try await Transcription.scan(reopened,recognize:{ _,_ in throw UnexpectedRecognition() }) == 0)
            #expect(try LibraryWriter.latest(root,path:path) == original)
        }
        let files = try FileManager.default.contentsOfDirectory(atPath:direct.folder.appendingPathComponent("转写").path)
        #expect(files.sorted() == (format == .current ? [filename,"attachments"] : [filename]).sorted())
    }

    private actor RecognitionBarrier {
        private var remaining: Int

        init(count: Int) { remaining = count }

        func finishTogether() async throws -> String {
            remaining -= 1
            let clock = ContinuousClock()
            let deadline = clock.now + .seconds(5)
            while remaining > 0 {
                guard clock.now < deadline else { throw URLError(.timedOut) }
                try await Task.sleep(for:.milliseconds(5))
            }
            return "并发转写"
        }
    }

    @Test func concurrentTranscriptionsFromBothRootsPublishOnce() async throws {
        let (parent,media,_,_) = try await fixture()
        let directRoot = try LibraryLocation(parent.location.folder.appendingPathComponent("Spark", isDirectory:true))
        let direct = try await LocalLibrary.load(LocalLibrary.scan(directRoot))
        let libraries = [parent,direct,parent,direct,parent,direct,parent,direct]
        let recognition = RecognitionBarrier(count:libraries.count)
        let count = try await withThrowingTaskGroup(of: Bool.self, returning: Int.self) { group in
            for library in libraries {
                let path = library.prefix + sparkRelativePath
                let asset = try #require(library.asset(path))
                group.addTask {
                    try await Transcription.transcribe(media,library:library,asset:asset,recognize:{ _,_ in
                        try await recognition.finishTogether()
                    })
                }
            }
            return try await group.reduce(0) { $0 + ($1 ? 1 : 0) }
        }
        #expect(count == 1)
        let filename = name(audio,path:sparkRelativePath)
        let folder = directRoot.folder.appendingPathComponent("转写")
        #expect(try FileManager.default.contentsOfDirectory(atPath:folder.path).sorted() == [filename,"attachments"].sorted())
        #expect(try FileManager.default.contentsOfDirectory(atPath:folder.appendingPathComponent("attachments").path)
            == [LibraryWriter.hash("并发转写") + ".spark.txt"])
        for root in [parent.location,directRoot] {
            let reopened = try await LocalLibrary.load(LocalLibrary.scan(root))
            let episode = try #require(reopened.articles.first { $0.title == "测试节目" })
            let transcript = reopened.prefix + "转写/" + filename
            #expect(episode.documents.contains { $0.tab == "transcript" && $0.path == transcript })
            #expect(try await Transcription.scan(reopened,recognize:{ _,_ in throw UnexpectedRecognition() }) == 0)
        }
    }

    @Test func concurrentPublicationPreservesTheExistingTranscript() async throws {
        let (library,media,asset,_) = try await fixture()
        let path = library.prefix + "转写/" + name(audio,path:sparkRelativePath)
        let written = try await Transcription.transcribe(media,library:library,asset:asset,recognize:{ _,_ in
            try LibraryWriter.write(library.location,path:path,text:"先保存的转写")
            return "后完成的转写"
        })
        #expect(!written)
        #expect(try LibraryWriter.latest(library.location,path:path) == "先保存的转写")
        #expect(try await Transcription.transcribe(media,library:library,asset:asset,mode:.channels,
                                                  recognize:{ _,_ in "独立的双声道转写" }))
    }
}
