import Foundation
import SparkMobile

/// A podcast written up the way the phone and Spark 1.0 do it: who speaks, the summary, and the edited manuscript.
enum EpisodeManuscript {
    /// The saved captions as paragraphs with their times. Nil when there are none, or when the text
    /// in the article is no longer theirs: then it must not be replaced by what is written from them.
    static func paragraphs(_ draft:EpisodeDraft, original:String, path:String, library:LocalLibrary) -> [(Double,String)]? {
        // Read from disk: collection stores the captions after the library was last scanned.
        guard let link = TranscriptEvidence.reference(original), let file = LibraryAsset.resolve(link,from:path),
              TranscriptEvidence.permitted(file), let raw = stored(file,in:library.location),
              OfflineCapture.Asset(data:Data(raw.utf8),ext:(file as NSString).pathExtension,episodeTranscript:true).name == (file as NSString).lastPathComponent,
              let timeline = OfflineCapture.parseCaptionData(Data(raw.utf8),format:(file as NSString).pathExtension.lowercased()),
              timeline.lines.count == timeline.seconds.count, !timeline.lines.isEmpty else { return nil }
        func letters(_ text:String) -> String {
            text.replacingOccurrences(of:"&amp;",with:"&").replacingOccurrences(of:"&gt;",with:">")
                .replacingOccurrences(of:"&lt;",with:"<").filter { $0.isLetter || $0.isNumber }
        }
        guard letters(timeline.text) == letters(draft.transcript) else { return nil }
        var result = [(Double,String)]()
        var text = "", start = 0.0
        for (at,line) in zip(timeline.seconds,timeline.lines) {
            if text.isEmpty { start = Double(at) } else { text += " " }
            text += line
            let ended = [".","?","!","。","？","！"].contains { line.hasSuffix($0) }
            // Long enough to tell who speaks, short enough that one person speaks in most of them.
            if (text.count >= 300 && ended) || text.count >= 700 { result.append((start,text)); text = "" }
        }
        if !text.isEmpty { result.append((start,text)) }
        return result
    }

    /// A caption file of the library, which the Markdown reader does not open. No link on the way is followed.
    private static func stored(_ path:String, in root:LibraryLocation) -> String? {
        guard !path.split(separator:"/").contains("..") else { return nil }
        let fd = open(root.folder.appendingPathComponent(path).path,O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        var st = stat()
        guard fstat(fd,&st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_size <= 8*1024*1024,
              let data = try? file.readToEnd() else { return nil }
        return String(validating:data,as:UTF8.self)
    }

    /// What the model already answered for one episode, so that trying again after a failure pays only for what is missing.
    actor Answers {
        private let folder:URL
        private var asked = Set<String>()
        init(root:URL, path:String, model:String) {
            folder = root.appendingPathComponent("manuscript").appendingPathComponent(LibraryWriter.hash(path + "\n" + model))
        }
        private func file(_ prompt:String) -> URL { folder.appendingPathComponent(LibraryWriter.hash(prompt) + ".txt") }
        /// Asked a second time in one run, the first answer was not good enough.
        func saved(_ prompt:String) -> String? {
            guard asked.insert(prompt).inserted else { return nil }
            return try? String(contentsOf:file(prompt),encoding:.utf8)
        }
        func keep(_ answer:String, for prompt:String) {
            try? FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
            try? answer.write(to:file(prompt),atomically:true,encoding:.utf8)
        }
        func drop(_ prompts:[String]) {
            for prompt in prompts { try? FileManager.default.removeItem(at:file(prompt)) }
        }
        func clear() { try? FileManager.default.removeItem(at:folder) }
    }

    static func write(_ draft:EpisodeDraft, paragraphs:[(Double,String)], cache:Answers?,
                      progress: @escaping @MainActor @Sendable (String)->Void,
                      check: @escaping @MainActor @Sendable () throws -> Void,
                      ask: @escaping EpisodeEdition.Ask) async throws -> String {
        let title = draft.title
        let sample = paragraphs.map(\.1).joined().prefix(12000)
        let han = sample.filter { $0 >= "一" && $0 <= "鿿" }.count
        let latin = sample.filter { $0.isASCII && $0.isLetter }.count
        let made = try await EpisodeEdition.make(
            title:title, show:draft.field("source"), description:String(draft.preface.prefix(3000)),
            seconds:draft.duration ?? Int(paragraphs.last?.0 ?? 0), paragraphs:paragraphs,
            language:latin > 4*han && latin > 0 ? "en" : "zh",
            video:EpisodeIndex.video(draft.field("url")), progress:{ await progress($0) },
            forget:{ await cache?.drop($0) }) { prompt,limit,timeout in
                try Task.checkCancellation()
                try await check()
                if let saved = await cache?.saved(prompt) { return saved }
                let answer = try await ask(prompt,limit,timeout)
                await cache?.keep(answer,for:prompt)
                return answer
            }
        var seen = Set<String>()
        let topics = Array(made.topics.map(PodcastEdition.line).filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }.prefix(6))
        var blocks = ["## 单集小结", "**" + PodcastEdition.line(made.tldr) + "**"]
        if !made.guests.isEmpty { blocks.append("嘉宾：" + made.guests.map(PodcastEdition.line).joined(separator:"、")) }
        if !topics.isEmpty { blocks.append("话题：" + topics.joined(separator:"、")) }
        blocks.append(made.summary)
        if !draft.extracts.isEmpty { blocks.append("## 原文摘录\n" + draft.extracts) }
        let text = try draft.editionHeader(tldr:made.tldr,topics:topics) + draft.preface + "\n"
            + blocks.joined(separator:"\n\n") + "\n\n## 整理稿\n\n" + made.manuscript + "\n"
        return text
    }
}

extension EpisodeDraft {
    func field(_ name:String) -> String {
        guard let line = header.first(where:{ $0.hasPrefix(name + ": ") }) else { return "" }
        let value = String(line.dropFirst(name.count + 2))
        return (try? JSONDecoder().decode(String.self,from:Data(value.utf8))) ?? value
    }

    /// The heading of the article, or the title in its header.
    var title:String {
        let heading = preface.components(separatedBy:"\n").first { $0.hasPrefix("# ") }
        return heading.map { String($0.dropFirst(2)) } ?? field("title")
    }
}
