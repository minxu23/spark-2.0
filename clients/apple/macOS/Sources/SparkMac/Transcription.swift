import Foundation
import Darwin
import CryptoKit
import AVFoundation
import Synchronization
import UniformTypeIdentifiers

enum Transcription {
    enum YouTubeStep: String, Sendable {
        case list = "读取字幕列表"
        case playlist = "读取视频列表"
        case captions = "下载字幕"
        case audio = "下载音轨"
        case video = "下载视频"
    }

    /// Everything 1.0 could transcribe. Not every ending is known to macOS as audio.
    static let pickable = [UTType.audio, .movie] + ["opus", "ogg", "mpga", "mpeg", "webm", "amr"].compactMap { UTType(filenameExtension: $0) }

    static let programs = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"

    /// `search` is where the program finds its own helpers.
    @discardableResult static func command(_ path:String,_ arguments:[String],timeout:TimeInterval,
                                           youtube: YouTubeStep?=nil, gate:YouTubeGate = .shared,
                                           search:String = programs) async throws -> Data {
        guard let youtube else {
            return try await runCommand(path,arguments,timeout:timeout,youtube:nil,capture:false,search:search)
        }
        let lists = youtube == .list || youtube == .playlist
        return try await gate.perform(resetOnSuccess: !lists) {
            try await runCommand(path,pacing + arguments,timeout:timeout,youtube:youtube.rawValue,capture:lists,search:search)
        }
    }

    /// Reset shared backoff only after the selected file is present and covers the episode.
    static func downloadCaptions(_ path:String, arguments:[String], timeout:TimeInterval,
                                 folder:URL, track:YouTubeCaptions.Track, duration:Int?,
                                 search:String = programs, gate:YouTubeGate = .shared) async throws -> CaptionTimeline {
        try await gate.perform(resetOnSuccess:true) {
            _ = try await runCommand(path,pacing + arguments,timeout:timeout,
                                     youtube:YouTubeStep.captions.rawValue,capture:false,search:search)
            var cues = try OfflineCapture.readTimeline(in:folder,languages:[track.code],format:track.format)
            cues.duration = duration
            return try YouTubeCaptions.checked(cues)
        }
    }

    private static let pacing = ["--concurrent-fragments","1","--retries","0","--fragment-retries","0",
                                 "--extractor-retries","0","--sleep-requests","1"]

    /// A long download from the media servers. They are not those that refuse a crowd, so nobody else waits for it.
    /// Only a refusal counts for the shared queue.
    static func longDownload(_ path:String,_ arguments:[String],timeout:TimeInterval,search:String,
                             gate:YouTubeGate = .shared) async throws {
        do {
            _ = try await runCommand(path,pacing + arguments,timeout:timeout,youtube:YouTubeStep.audio.rawValue,capture:false,search:search)
        } catch let refusal as LibraryWriter.Failure where refusal.pauseYouTube {
            try await gate.perform { throw refusal }
        }
    }

    private static func runCommand(_ path:String,_ arguments:[String],timeout:TimeInterval,
                                   youtube:String?,capture:Bool,search:String) async throws -> Data {
        let output = capture ? tmpfile() : nil
        let diagnostic = youtube == nil ? nil : tmpfile()
        defer {
            if let output {fclose(output)}
            if let diagnostic {fclose(diagnostic)}
        }
        guard (!capture || output != nil), (youtube == nil || diagnostic != nil) else {throw LibraryIssue.unavailable}
        let process = Process()
        process.executableURL = URL(fileURLWithPath:path)
        process.arguments = arguments
        process.standardOutput = output.map {FileHandle(fileDescriptor:fileno($0),closeOnDealloc:false)} ?? FileHandle.nullDevice
        process.standardError = diagnostic.map {FileHandle(fileDescriptor:fileno($0),closeOnDealloc:false)} ?? FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        process.environment = ["HOME":NSHomeDirectory(),"HF_HUB_OFFLINE":"1","TRANSFORMERS_OFFLINE":"1",
                               "PATH":search]
        try Task.checkCancellation()
        do { try process.run() } catch {
            if let youtube {throw LibraryWriter.Failure(youtube+"失败，无法启动 yt-dlp。",sourceIssue:.unavailable)}
            throw error
        }
        let deadline = Date().addingTimeInterval(timeout)
        do {
            while process.isRunning {
                if Date() > deadline {
                    if let youtube {throw LibraryWriter.Failure(youtube+"超时，请稍后重试。", sourceIssue:.unavailable)}
                    throw URLError(.timedOut)
                }
                try await Task.sleep(for:.milliseconds(200))
            }
        } catch {
            if process.isRunning {
                process.terminate()
                if youtube != nil {
                    // Keep the gate until our child has actually stopped, even on cancellation.
                    await Task.detached {
                        for _ in 0..<10 where process.isRunning {
                            try? await Task.sleep(for:.milliseconds(100))
                        }
                        if process.isRunning { kill(process.processIdentifier,SIGKILL) }
                        process.waitUntilExit()
                    }.value
                }
            }
            throw error
        }
        try Task.checkCancellation()
        func bytes(_ file:UnsafeMutablePointer<FILE>?,limit:Int) throws -> Data {
            guard let file else {return Data()}
            let reader=FileHandle(fileDescriptor:fileno(file),closeOnDealloc:false)
            try reader.seek(toOffset:0)
            return try reader.read(upToCount:limit) ?? Data()
        }
        if let youtube {
            let message=String(decoding:try bytes(diagnostic,limit:65536),as:UTF8.self)
            let issue = YouTubeCaptions.failure(youtube,message)
            if process.terminationStatus != 0 || issue.pauseYouTube || issue.sourceIssue == .access {
                throw issue
            }
        }
        guard process.terminationStatus == 0 else { throw LibraryWriter.Failure("转写失败，请检查 ffmpeg、Qwen3-ASR 本地模型及音轨。") }
        return try bytes(output,limit:32*1024*1024)
    }

    struct Recognition: Sendable {
        let text: String
        let original: OfflineCapture.Asset

        init(text:String, raw:String, format:String = "txt") {
            self.text = text
            original = .init(data:Data(raw.utf8),ext:format,episodeTranscript:true)
        }
    }

    private static func input(_ url:URL) -> [String] {
        ["-nostdin","-v","error","-protocol_whitelist","file",
         "-format_whitelist","mov,mp4,m4a,3gp,3g2,mj2,mp3,wav,flac,ogg,aac,matroska,webm,aiff,mpeg,amr","-i",url.path]
    }

    static func decode(_ url:URL, to audio:URL) async throws {
        try await command("/opt/homebrew/bin/ffmpeg",input(url)+["-vn","-ar","16000","-ac","1",audio.path],timeout:900)
    }

    static func recognize(_ url:URL, mode:SpeakerMode = .plain) async throws -> String {
        try await recognizeWithSource(url,mode:mode).text
    }

    static func recognizeWithSource(_ url:URL, mode:SpeakerMode = .plain, verifyCoverage:Bool = false, videoDuration:Int? = nil) async throws -> Recognition {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("SparkASR-" + UUID().uuidString)
        try FileManager.default.createDirectory(at:temp,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer { try? FileManager.default.removeItem(at:temp) } // 仅本次生成的私有中间文件
        let audio = temp.appendingPathComponent("audio.wav")
        let tool = NSHomeDirectory() + "/.local/bin/mlx-qwen3-asr"
        let input = Self.input(url)
        if mode != .channels { try await decode(url,to:audio) }
        if mode != .plain {
            return try await SpeakerTranscript.recognizeWithSource(audio,mode:mode,tool:tool,temp:temp,input:input)
        }
        if verifyCoverage {
            let wav = try AVAudioFile(forReading:audio)
            let seconds = Double(wav.length) / wav.fileFormat.sampleRate
            guard seconds.isFinite, seconds > 0, seconds <= 864000 else {throw LibraryIssue.changed}
            try await command(tool,["--model","Qwen/Qwen3-ASR-1.7B","--output-dir",temp.path,
                "--output-format","json","--timestamps","--no-progress",audio.path],timeout:7200)
            let data = try Data(contentsOf:temp.appendingPathComponent("audio.json"))
            let speech = try JSONDecoder().decode(SpeakerTranscript.self,from:data)
            return try verifiedRecognition(speech,duration:seconds,videoDuration:videoDuration)
        }
        try await command(tool,["--model","Qwen/Qwen3-ASR-1.7B","--output-dir",temp.path,"--output-format","txt","--no-progress",audio.path],timeout:7200)
        let bytes = try Data(contentsOf:temp.appendingPathComponent("audio.txt"))
        guard let raw = String(validating:bytes,as:UTF8.self) else { throw LibraryIssue.changed }
        let text = raw.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !text.isEmpty else { throw LibraryWriter.Failure("没有识别出语音。") }
        return Recognition(text:text,raw:raw)
    }

    static func verifiedRecognition(_ speech:SpeakerTranscript,duration:Double,videoDuration:Int? = nil) throws -> Recognition {
        let text = speech.text.trimmingCharacters(in:.whitespacesAndNewlines)
        let ends = (speech.segments ?? []).compactMap { segment -> Double? in
            guard segment.start >= 0, segment.end > segment.start, segment.end <= duration + 2,
                  !segment.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { return nil }
            return segment.end
        }
        guard duration.isFinite, duration > 0, duration <= 864000, speech.truncated != true, !text.isEmpty,
              let last = ends.max(), !CaptionTimeline.incomplete(last:Int(last),duration:max(Int(duration),videoDuration ?? 0)) else {
            throw LibraryWriter.Failure("转写未覆盖完整节目或缺少有效时间戳，请检查本机对齐模型。", sourceIssue:.incomplete)
        }
        return Recognition(text:text,raw:speech.text)
    }

    private struct ExistingTranscript: Error {}

    private static func exists(_ root: LibraryLocation, path: String, names: [String],
                               createdAfter: timespec? = nil) throws -> Bool {
        guard let (directory, _) = try? LibraryWriter.directory(root,path,create:false) else { return false }
        defer { try? directory.close() }
        for name in names {
            var entry = stat()
            if fstatat(directory.fileDescriptor,name,&entry,AT_SYMLINK_NOFOLLOW) == 0 {
                guard entry.st_mode & S_IFMT == S_IFREG else { throw LibraryWriter.Conflict() }
                try LibraryWriter.requireCurrentParent(root,path:path,matching:directory.fileDescriptor)
                // Legacy filenames only prove a metadata match. A later audio change invalidates it
                // even when mtime was restored. Compare against the note's creation time so
                // an in-place note edit cannot make a stale legacy transcript current.
                if let createdAfter, !later(entry.st_birthtimespec, than: createdAfter) { continue }
                return true
            }
            guard errno == ENOENT else { throw LibraryIssue.unavailable }
        }
        return false
    }

    private static func later(_ time: timespec, than other: timespec) -> Bool {
        time.tv_sec > other.tv_sec || (time.tv_sec == other.tv_sec && time.tv_nsec > other.tv_nsec)
    }

    private static func status(_ file: FileHandle) throws -> stat {
        var info = stat()
        guard fstat(file.fileDescriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw LibraryIssue.changed
        }
        return info
    }

    private static func matches(_ current: stat, _ original: stat) -> Bool {
        current.st_dev == original.st_dev && current.st_ino == original.st_ino &&
            current.st_size == original.st_size &&
            current.st_mtimespec.tv_sec == original.st_mtimespec.tv_sec &&
            current.st_mtimespec.tv_nsec == original.st_mtimespec.tv_nsec &&
            current.st_ctimespec.tv_sec == original.st_ctimespec.tv_sec &&
            current.st_ctimespec.tv_nsec == original.st_ctimespec.tv_nsec
    }

    private static func fingerprint(_ input: FileHandle, length: Int64, copyingTo output: FileHandle? = nil) throws -> String {
        var hash = SHA256()
        var remaining = length
        while remaining > 0 {
            try Task.checkCancellation()
            guard let chunk = try input.read(upToCount: Int(min(1_048_576, remaining))), !chunk.isEmpty else {
                throw LibraryIssue.changed
            }
            hash.update(data: chunk)
            try output?.write(contentsOf: chunk)
            remaining -= Int64(chunk.count)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static let digests = Mutex<[String: String]>([:])

    struct AttachmentPath {
        let canonical: String
        let legacyPaths: [String]
        private let inSpark: Bool

        init(_ path: String, prefix: String, root: LibraryLocation) {
            if !prefix.isEmpty, path.hasPrefix(prefix) {
                canonical = String(path.dropFirst(prefix.count))
                legacyPaths = [path, canonical]
                inSpark = true
            } else {
                canonical = path
                inSpark = prefix.isEmpty && root.folder.lastPathComponent == "Spark"
                legacyPaths = inSpark ? [path, "Spark/" + path] : [path]
            }
        }

        private var version: String { inSpark ? "audio-v2" : "audio-v1" }

        var reference: String {
            LibraryWriter.hash(inSpark ? version + "\n" + canonical : canonical)
        }

        var references: [String] {
            inSpark ? [reference] + legacyPaths.map(LibraryWriter.hash) : [reference]
        }

        func identity(digest: String, mode: SpeakerMode) -> String {
            Self.identity(digest: digest, mode: mode, path: canonical, version: version)
        }

        static func identity(digest: String, mode: SpeakerMode, path: String, version: String = "audio-v1") -> String {
            LibraryWriter.hash(version + "\n" + digest + "\n" + mode.rawValue + "\n" + path)
        }
    }

    struct AudioSource {
        let url: URL
        let asset: LibraryAsset?
        let input: FileHandle
        let original: stat
        private let legacyMetadata: String

        init(_ file: URL, asset: LibraryAsset?) throws {
            self.asset = asset
            url = asset.map { $0.location.folder.appendingPathComponent($0.path) } ?? file
            input = try Self.open(url, asset: asset)
            original = try Transcription.status(input)
            let attributes = try URL(fileURLWithPath: url.path).resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            legacyMetadata = String(attributes.fileSize ?? 0)
                + String(attributes.contentModificationDate?.timeIntervalSince1970 ?? 0)
            try requireCurrent()
        }

        func legacyKey(path: String) -> String { path + legacyMetadata }

        private static func open(_ url: URL, asset: LibraryAsset?) throws -> FileHandle {
            if let asset { return try asset.openVerified(limit: 1_073_741_824).0 }
            let fd = Darwin.open(url.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
            guard fd >= 0 else { throw LibraryIssue.unavailable }
            return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        }

        func requireCurrent() throws {
            let current = try Self.open(url, asset: asset)
            defer { try? current.close() }
            guard try Transcription.matches(Transcription.status(current), original) else { throw LibraryIssue.changed }
        }

        // Persist the state alongside the digest so unchanged files need no hashing after relaunch.
        // Inode and nanosecond ctime detect replacement or rewriting even when mtime is restored.
        var revision: String {
            let mtime = original.st_mtimespec
            let ctime = original.st_ctimespec
            let birth = original.st_birthtimespec
            return "v1:\(original.st_dev):\(original.st_ino):\(original.st_size):\(mtime.tv_sec):\(mtime.tv_nsec):"
                + "\(ctime.tv_sec):\(ctime.tv_nsec):\(birth.tv_sec):\(birth.tv_nsec)"
        }

        func digest() throws -> String {
            try Task.checkCancellation()
            let key = revision
            if let cached = Transcription.digests.withLock({ $0[key] }) {
                try requireCurrent()
                return cached
            }
            try input.seek(toOffset: 0)
            let digest = try Transcription.fingerprint(input, length: original.st_size)
            try requireCurrent()
            Transcription.digests.withLock {
                if $0.count >= 4096 { $0.removeAll(keepingCapacity: true) }
                $0[key] = digest
            }
            return digest
        }

        func legacyTranscriptIsCurrent(_ root: LibraryLocation, path: String, names: [String]) throws -> Bool {
            // A second name, such as the one in the sync folder of 1.0, moves ctime without a change to the audio.
            var changed = original.st_ctimespec
            if original.st_nlink > 1 {
                changed = Transcription.later(original.st_mtimespec, than: original.st_birthtimespec) ? original.st_mtimespec : original.st_birthtimespec
            }
            return try Transcription.exists(root, path: path, names: names, createdAfter: changed)
        }
    }

    static func transcribe(_ file:URL,library:LocalLibrary,asset:LibraryAsset? = nil,mode:SpeakerMode = .plain,
                           recognize: (@Sendable (URL, SpeakerMode) async throws -> String)? = nil,
                           authorized:@MainActor @Sendable () -> Bool = {true}) async throws -> Bool {
        let source = try AudioSource(file, asset: asset)
        let input = source.input
        defer { try? input.close() }
        let fileName = source.url.deletingPathExtension().lastPathComponent
        let path = asset?.path ?? file.path
        let attachment = asset.map { AttachmentPath($0.path, prefix: library.prefix, root: library.location) }
        let legacyPaths = attachment?.legacyPaths ?? [path]
        let legacyNames = legacyPaths.flatMap { oldPath -> [String] in
            let key = source.legacyKey(path: oldPath)
            let identity = LibraryWriter.hash(mode == .plain ? key : key + mode.rawValue)
            return [identity + ".md", LibraryWriter.readableMarkdownName(fileName, identity: identity)]
        }
        let digest = try source.digest()
        let identity = attachment?.identity(digest: digest, mode: mode)
            ?? AttachmentPath.identity(digest: digest, mode: mode, path: path)
        let name = LibraryWriter.readableMarkdownName(fileName, identity: identity)
        let oldNames = legacyPaths.map { oldPath in
            LibraryWriter.readableMarkdownName(fileName, identity: AttachmentPath.identity(digest: digest, mode: mode, path: oldPath))
        }.filter { $0 != name }
        let target = library.prefix + "转写/" + name
        func previousTranscriptExists() throws -> Bool {
            try exists(library.location, path: target, names: oldNames)
                || source.legacyTranscriptIsCurrent(library.location, path: target, names: legacyNames)
        }

        if try exists(library.location, path: target, names: [name]) || previousTranscriptExists() { return false }

        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("SparkASRInput-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: temp) }
        let copy = temp.appendingPathComponent(source.url.lastPathComponent)
        guard FileManager.default.createFile(atPath: copy.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw LibraryIssue.unavailable
        }
        do {
            let output = try FileHandle(forWritingTo: copy)
            defer { try? output.close() }
            try input.seek(toOffset: 0)
            guard try fingerprint(input, length: source.original.st_size, copyingTo: output) == digest else { throw LibraryIssue.changed }
            try source.requireCurrent()
        }

        let result: Recognition
        if let recognize {
            let text = try await recognize(copy,mode)
            result = Recognition(text:text,raw:text)
        } else {
            result = try await recognizeWithSource(copy,mode:mode)
        }
        try Task.checkCancellation()
        let podcast = path.contains("播客") || (asset != nil && library.articles.contains { article in
            article.kind == "播客" && !article.meta.audio.isEmpty && article.documents.contains {
                LibraryAsset.resolve(article.meta.audio,from:$0.path) == path
            }
        })
        let original = podcast ? try EpisodeTranscript(result.original) : nil
        var note = LibraryWriter.document(fileName+" · 文字记录",kind:podcast ? "播客":"会议",
                                          source:"本机转写",body:"## 文字记录\n\n"+result.text,
                                          transcript:original?.link)
        if let attachment {
            let reference = LibraryWriter.hash(source.legacyKey(path: attachment.canonical))
            note = "---\ntranscript_for: \(reference)\ntranscript_audio_path: \(attachment.reference)\n"
                + "transcript_audio_sha256: \(digest)\ntranscript_audio_revision: \(source.revision)\n" + note.dropFirst(4)
        }
        guard await authorized() else { throw CancellationError() }
        try Task.checkCancellation()
        try source.requireCurrent()
        do {
            return try LibraryWriter.write(library.location, path: target, text: note, deduplicate: true) {
                try Task.checkCancellation()
                try source.requireCurrent()
                if try previousTranscriptExists() { throw ExistingTranscript() }
                if let original {
                    try original.store(beside:target,in:library)
                    try source.requireCurrent()
                }
            }
        } catch is ExistingTranscript {
            return false
        } catch let error as LibraryWriter.Failure {
            // An exclusive publication can lose to another run after the writer's first check.
            if try exists(library.location, path: target, names: [name]) { return false }
            throw error
        }
    }

    static func scan(_ library:LocalLibrary,mode:SpeakerMode = .plain,
                     recognize: (@Sendable (URL, SpeakerMode) async throws -> String)? = nil,
                     authorized:@MainActor @Sendable () -> Bool = {true}) async throws -> Int {
        var added = 0, failed = 0
        // YouTube acquisitions have their own explicit subtitle-first workflow.
        let handled=Set(library.articles.flatMap { article in
            article.documents.compactMap { doc -> String? in
                let original=article.originals[doc.path] ?? ""
                guard original.contains("\nspark_subtitles: true\n") || original.contains("\nspark_youtube: true\n")
                    || EpisodeIndex.video(article.meta.episodeURL?.absoluteString ?? "") != nil
                    || article.documents.contains(where: { document in
                        // Locally generated transcripts are checked against the audio in transcribe.
                        document.tab == "transcript" && !document.path.hasPrefix(library.prefix + "转写/")
                    }) else {return nil}
                return LibraryAsset.resolve(doc.video ?? article.meta.audio,from:doc.path)
            }
        })
        for path in library.assets.keys.sorted() where !handled.contains(path) {
            guard let asset = library.asset(path),asset.mime.hasPrefix("audio/") || asset.mime.hasPrefix("video/") else { continue }
            try Task.checkCancellation()
            guard await authorized() else {throw CancellationError()}
            do { if try await transcribe(library.location.folder.appendingPathComponent(path),library:library,asset:asset,mode:mode,recognize:recognize,authorized:authorized) { added += 1 } }
            catch { try Task.checkCancellation(); failed += 1 }
        }
        if failed > 0 { throw LibraryWriter.Failure("新增 \(added) 份转写，\(failed) 份失败。请检查本机模型和音轨。") }
        return added
    }
}
