import SwiftUI
import SparkIngestion

/// What an episode on the shelf still lacks: a transcript, or the organized manuscript.
/// Audio is fetched only on the person's request and is not kept.
struct EpisodeCompletion: Equatable, Sendable {
    enum Step: Equatable, Sendable {
        /// The audio address saved with the episode; nil when the feed keeps it private.
        case transcribe(URL?)
        case organize
    }
    let path: String
    let original: String
    let step: Step

    init?(_ article: Article) {
        guard article.kind == "播客", article.legacyEntry == nil, article.originals.count == 1,
              let document = article.originals.first else { return nil }
        path = document.key
        original = document.value
        if EpisodeWriter.pendingSummary(original) {
            step = .organize
        } else if article.meta.audio.isEmpty, FeedResult.rssLinkOnly(original), !article.isTextPost {
            step = .transcribe(EpisodeAudio.address(original).flatMap { EpisodeAudio.allows($0) ? $0 : nil })
        } else { return nil }
    }

    /// The same manuscript a captioned video is saved as, waiting to be organized.
    static func manuscript(_ original:String, transcript:Transcription.Recognition) throws -> (String,EpisodeTranscript) {
        let captions = String(decoding:transcript.original.data,as:UTF8.self)
        let notes = EpisodeNotes(captions)
        guard !notes.paragraphs.isEmpty, original.hasPrefix("---\n"), let end = original.range(of:"\n---\n") else {
            throw LibraryWriter.Failure("没有识别出语音。")
        }
        let attachment = try EpisodeTranscript(transcript.original)
        var header = original[..<end.lowerBound].split(separator:"\n",omittingEmptySubsequences:false)
            .filter { $0 != "spark_rss_link: true" }.joined(separator:"\n")
        header += "\nspark_subtitles: true\nspark_text_source: local_asr\nspark_transcript: \"\(attachment.link)\""
        header += "\nspark_summary: pending\nspark_transcript_sha256: "
            + LibraryWriter.hash(notes.paragraphs.joined(separator:"\n\n"))
        var body = String(original[end.upperBound...])
        while body.hasSuffix("\n") { body.removeLast() }
        return (header + "\n---\n" + body + "\n\n" + notes.markdown + "\n", attachment)
    }
}

extension Article {
    /// A podcast feed also carries written posts, whose enclosure is only the cover picture.
    var isTextPost:Bool {
        guard kind == "播客", meta.audio.isEmpty, originals.count == 1, let original = originals.values.first,
              FeedResult.rssLinkOnly(original), let media = EpisodeAudio.address(original) else { return false }
        return ["jpg","jpeg","png","gif","webp","avif"].contains(media.pathExtension.lowercased())
    }
    /// A written post is translated and summarized like any other information article.
    var processingKind:String { isTextPost ? "信息" : kind }
}

enum EpisodeAudio {
    static let limit = 600_000_000

    /// The enclosure written at the foot of a link-only item.
    static func address(_ original:String) -> URL? {
        let line = original.split(separator:"\n").last { $0.hasPrefix("[媒体](<") && $0.hasSuffix(">)") }
        return line.flatMap { URL(string:String($0.dropFirst("[媒体](<".count).dropLast(2))) }
    }

    static func allows(_ url:URL) -> Bool {
        guard LocalTasks.valid(url), let host = url.host?.lowercased() else { return false }
        return host != "localhost" && !host.hasSuffix(".local") && !host.contains(":")
            && host.contains(where:{ $0.isLetter })
    }

    /// Podcast audio usually passes through several counting addresses before the file.
    private final class Redirects: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_ session:URLSession, task:URLSessionTask, willPerformHTTPRedirection response:HTTPURLResponse,
                        newRequest request:URLRequest, completionHandler:@escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(request.url.map(EpisodeAudio.allows) == true ? request : nil)
        }
    }

    /// Downloads into `folder`, which the caller removes.
    static func download(_ url:URL, into folder:URL) async throws -> URL {
        guard allows(url) else { throw URLError(.badURL) }
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 3600
        let session = URLSession(configuration:config,delegate:Redirects(),delegateQueue:nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url:url)
        request.setValue("Spark/1.0",forHTTPHeaderField:"User-Agent")
        let (bytes,response) = try await session.bytes(for:request)
        guard (response as? HTTPURLResponse)?.statusCode == 200, response.expectedContentLength <= limit,
              let mime = response.mimeType.map(LibraryAsset.commonType), mime.hasPrefix("audio/"),
              let ext = LibraryAsset.types.keys.sorted().first(where:{ LibraryAsset.types[$0] == mime })
        else { throw LibraryWriter.Failure("没有取到可转写的音频。") }
        let file = folder.appendingPathComponent("episode." + ext)
        guard FileManager.default.createFile(atPath:file.path,contents:nil,attributes:[.posixPermissions:0o600]) else {
            throw LibraryIssue.unavailable
        }
        let output = try FileHandle(forWritingTo:file)
        defer { try? output.close() }
        var buffer = Data(), count = 0
        for try await byte in bytes {
            buffer.append(byte)
            if buffer.count == 1 << 16 {
                count += buffer.count
                guard count <= limit else { throw LibraryWriter.Failure("音频超过600 MB，未下载。") }
                try Task.checkCancellation()
                try output.write(contentsOf:buffer)
                buffer.removeAll(keepingCapacity:true)
            }
        }
        try output.write(contentsOf:buffer)
        return file
    }
}

extension LibraryJobs {
    func complete(_ article:Article, workspace:Workspace, approval:ModelConnection? = nil,
                  download:@escaping @Sendable (URL,URL) async throws -> URL = EpisodeAudio.download,
                  recognize:@escaping @Sendable (URL) async throws -> Transcription.Recognition = {
                      try await Transcription.recognizeWithSource($0,verifyCoverage:true)
                  },
                  podcastPrompt:(@Sendable (String,String) async throws -> String)? = nil) {
        guard !busy, let item = EpisodeCompletion(article), let library = workspace.local,
              accepts(library.location) else { return }
        let target = self.target(.episode)
        let cloud = target.provider != .local ? target : nil
        guard cloud == approval else { importSummary = "模型已变化，请重新确认。"; return }
        busy = true
        importSummary = ""
        importProgress = "正在核对节目"
        task = tracked("补齐节目", article.title) { note in
            defer { busy = false; importProgress = ""; task = nil }
            var current = item.original
            var saved = false
            do {
                let check: @MainActor @Sendable (String) throws -> Void = { [self] expected in
                    try Task.checkCancellation()
                    guard try LibraryWriter.latest(library.location,path:item.path).utf8.elementsEqual(expected.utf8)
                    else { throw LibraryWriter.Conflict() }
                    try checkPodcastWrite(workspace,location:library.location,path:item.path)
                }
                try check(current)
                if case .transcribe(let address) = item.step {
                    guard let address else { throw LibraryWriter.Failure("这个订阅没有保存音频地址。") }
                    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SparkEpisode-" + UUID().uuidString)
                    try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
                    defer { try? FileManager.default.removeItem(at:folder) }
                    importProgress = "正在下载音频"
                    let audio = try await download(address,folder)
                    try check(current)
                    importProgress = "正在本机转写，长节目需要较长时间"
                    let (text,attachment) = try EpisodeCompletion.manuscript(current,transcript:try await recognize(audio))
                    try check(current)
                    try LibraryWriter.write(library.location,path:item.path,text:text,expected:current) {
                        try attachment.store(beside:item.path,in:library)
                    }
                    current = text
                    saved = true
                }
                try await EpisodeWriter.completeSummary(library:library,path:item.path,original:current,model:target.model,
                    progress:{ [self] step in importProgress = step },translationRoot:translationRoot,approvedCloud:cloud,
                    podcastPrompt:podcastPrompt,checkPodcastWrite:{ [self] in
                        guard self.target(.episode) == target else { throw LibraryIssue.changed }
                        try checkPodcastWrite(workspace,location:library.location,path:item.path)
                    })
                saved = true
                importSummary = "已补齐整理稿与小结"
            } catch {
                let reason = Task.isCancelled ? "已取消" : EpisodeWriter.summaryFailure(error)
                importSummary = saved ? "转写稿已保存 · " + reason : reason
                note.failure = importSummary
            }
            if saved, let fresh = try? await LocalLibrary.load(LocalLibrary.scan(library.location),replacing:library),
               workspace.jobs === self { workspace.reload(fresh,editedPath:item.path) }
        }
    }
}

/// Shown above an episode that has no organized manuscript yet.
struct EpisodeCompletionBar: View {
    let workspace:Workspace
    let article:Article
    let item:EpisodeCompletion
    @State private var confirm:ModelConnection?
    @State private var ask = false
    @State private var started = false

    var body:some View {
        if let jobs = workspace.jobs {
            HStack(spacing:12) {
                VStack(alignment:.leading,spacing:3) {
                    Text(item.step == .organize ? "这期还没有整理完成。" : "没有字幕，这期还没有整理。")
                    if started, !jobs.importSummary.isEmpty, !jobs.busy {
                        Text(jobs.importSummary).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if jobs.busy {
                    if !started {
                        Text("另一项任务正在进行，完成后可以点。").foregroundStyle(.secondary)
                    } else {
                        ProgressView().controlSize(.small)
                        Text(jobs.importProgress).lineLimit(1).foregroundStyle(.secondary)
                        Button("停止") { jobs.task?.cancel() }
                    }
                } else if item.step != .transcribe(nil) {
                    Button(item.step == .organize ? "继续整理" : "下载音频并转写") {
                        let target = jobs.target(.episode)
                        confirm = target.provider == .local ? nil : target
                        // Organizing with a local model costs nothing and downloads nothing.
                        if item.step == .organize, confirm == nil { run(jobs) } else { ask = true }
                    }
                }
            }
            .font(.callout).padding(.horizontal,18).padding(.vertical,9)
            .confirmationDialog(item.step == .organize ? "继续整理这期节目？" : "下载音频并转写？",
                                isPresented:$ask,titleVisibility:.visible) {
                Button("开始") { run(jobs) }
                Button("取消",role:.cancel) {}
            } message: {
                Text((item.step == .organize ? "" : "音频只临时下载到本机转写，完成后删除。")
                     + (confirm.map { "转写正文（播客另含节目标题、节目名和稿件开头的简介）将分批发送至 " + $0.description + " 翻译和整理，可能产生费用。" } ?? ""))
            }
        }
    }

    private func run(_ jobs:LibraryJobs) {
        started = true
        jobs.complete(article,workspace:workspace,approval:confirm)
    }
}
