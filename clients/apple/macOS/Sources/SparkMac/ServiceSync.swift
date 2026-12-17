import Foundation

/// Selective sync exchanges the displayed text only. Legacy and personal originals
/// are never overwritten. Downloads live in a dedicated managed Markdown copy.
@MainActor final class SyncReceipts {
    struct Receipt: Codable {
        let remote: String
        let revision: Int
        let content: String
    }
    private let defaults: UserDefaults?
    private var volatile = [String:Receipt]()
    init(_ defaults:UserDefaults?) { self.defaults = defaults }

    subscript(_ key:String) -> Receipt? {
        get {
            if let data = defaults?.data(forKey:"spark2.sync."+key) {
                return try? JSONDecoder().decode(Receipt.self,from:data)
            }
            return volatile[key]
        }
        set {
            volatile[key] = newValue
            if let newValue { defaults?.set(try? JSONEncoder().encode(newValue),forKey:"spark2.sync."+key) }
        }
    }
}

@MainActor struct ServiceSync {
    let link: ServiceLink
    let library: LocalLibrary
    let book: SyncReceipts

    private func digest(_ pieces:[String]) -> String {
        LibraryWriter.hash(pieces.map { String($0.utf8.count) + ":" + $0 }.joined())
    }

    private var account: String {
        digest([library.location.storageID, link.id, link.info.member])
    }

    func copyPath(_ key:String) -> String {
        library.prefix + "笔记/服务同步/" + digest([account,key]) + ".md"
    }

    private func header(_ doc:ServiceConnection.Document, _ body:String) throws -> String {
        let title = doc.title.components(separatedBy:.newlines).joined(separator:" ")
        let encoded = String(decoding:try JSONEncoder().encode(title),as:UTF8.self)
        return """
        ---
        title: \(encoded)
        kind: 随手记
        source: \(link.name)
        sync_revision: \(doc.rev)
        sync_digest: \(LibraryWriter.hash(body))
        ---

        """
    }

    func accept(_ doc:ServiceConnection.Document) throws {
        guard doc.owner == link.info.member, !doc.archived, let body = doc.body else {
            throw ServiceConnection.Failure(code:403)
        }
        let path = copyPath(doc.id)
        let previous = try? LibraryWriter.latest(library.location,path:path)
        let fileKey = digest([account,"download",path])
        let text = try header(doc,body)+body
        if let previous {
            guard let last = book[fileKey], last.revision <= doc.rev,
                  last.content == LibraryWriter.hash(previous) else {throw LibraryWriter.Conflict()}
            if previous == text {return}
        }
        try LibraryWriter.write(library.location,path:path,text:text,expected:previous)
        book[fileKey] = .init(remote:doc.id,revision:doc.rev,content:LibraryWriter.hash(text))
        book[digest([account,"local:"+path])] = .init(remote:doc.id,revision:doc.rev,content:"")
    }

    func send(_ article:Article) async throws -> ServiceConnection.Revision {
        let body = article.sections.joined(separator:"\n\n")
        let binding = digest([account,article.id])
        let receipt = book[binding]
        let key = receipt?.remote ?? binding
        let base = receipt?.revision ?? 0
        let content = digest([article.title,body])
        if receipt?.content == content {
            let actual = try await link.api.read(key)
            guard actual.rev == base, actual.body == body, actual.title == article.title else {
                throw ServiceConnection.Failure(code:409)
            }
            return .init(id:key,rev:base)
        }
        let request = digest([key,String(base),content])
        let revision = try await link.api.save(id:key,base:base,title:article.title,body:body,request:request)
        let actual = try await link.api.read(key)
        guard actual.rev == revision.rev, actual.body == body, actual.title == article.title else {
            throw ServiceConnection.Failure(code:409)
        }
        book[binding] = .init(remote:key,revision:revision.rev,content:content)
        return revision
    }
}

extension ServiceLink {
    // A lost submit response is recovered by replay, including across launches.
    func episodeRequest(video:String, audio:Bool) -> String {
        LibraryWriter.hash([id,info.member,video,audio ? "audio":"captions"].joined(separator:"/"))
    }
}

extension ServiceSync {
    /// Admit results only for a verified job. A legacy manuscript always wins.
    func importEpisode(_ job:ServiceConnection.Job, title:String, kind:String) async throws -> LocalLibrary {
        guard job.state == "done", let video = job.video, EpisodeIndex.video(video) == video,
              let summary = job.summary, !summary.isEmpty, let transcript = job.transcript, !transcript.isEmpty,
              let source = job.source, ["youtube","local_asr"].contains(source) else {
            throw LibraryIssue.noReadableFiles
        }
        let fresh = try await LocalLibrary.load(LocalLibrary.scan(library.location),replacing:library)
        guard EpisodeIndex(fresh).videos[video] == nil else {
            throw LibraryWriter.Failure("本机已有这期节目，已保留原稿。")
        }
        let safeTitle = title.components(separatedBy:.newlines).joined(separator:" ")
        let category = kind == "会议" ? "会议":"播客"
        let path = fresh.prefix + category + "/" + LibraryWriter.hash("youtube:" + video) + ".md"
        let url = "https://www.youtube.com/watch?v=" + video
        let body = "## 内容摘要（" + link.name + "）\n\n" + summary + "\n\n## 整理稿\n\n" + transcript
        let raw = LibraryWriter.document(safeTitle,kind:category,source:link.name,body:body,link:url)
        let text = "---\nspark_subtitles: true\nspark_summary: complete\nspark_text_source: " + source + "\n" + raw.dropFirst(4)
        try Task.checkCancellation()
        try LibraryWriter.write(fresh.location,path:path,text:text)
        return try await LocalLibrary.load(LocalLibrary.scan(fresh.location),replacing:fresh)
    }
}
