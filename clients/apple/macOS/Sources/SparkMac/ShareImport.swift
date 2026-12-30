import AppKit
import SparkMobile
import SwiftUI

/// What the share extension left is put into the open library, one thing after the other.
/// It leaves the folder only once it is in the library.
@MainActor enum ShareImport {
    private static var running = false

    static var inbox: InboxFolder? {
        // A copy that runs for a check or without a bundle must not take what was shared.
        guard !MediaWindowCheck.requested, !ReaderPreferences.preview, Bundle.main.bundleIdentifier?.hasPrefix("local.spark2.macos") == true else { return nil }
        return ShareFolder.inbox()
    }

    /// The folder, and the colours for the sheet. The extension cannot make the folders above its own.
    static func prepare(palette: Palette) {
        guard let inbox else { return }
        inbox.prepare()
        inbox.look = (palette, .system)
    }

    static func run(_ workspace: Workspace, from folder: InboxFolder? = ShareImport.inbox,
                    pictureFetch: @escaping OfflineCapture.PictureFetch = OfflineCapture.download,
                    read: @escaping @MainActor (URL) async throws -> WebCapture.ArchivePage = { try await WebCapture().readForArchive($0) }) async {
        guard !running, let inbox = folder else { return }
        running = true
        defer { running = false }
        var failed = Set<UUID>()
        // What arrives while one is read is taken too.
        while let library = workspace.local, let jobs = workspace.jobs, !jobs.busy, jobs.accepts(library.location),
              let item = inbox.load().items.reversed().first(where: { !failed.contains($0.id) }) {
            let id = item.id.uuidString.lowercased()
            do {
                if !library.articles.contains(where: { $0.sparkID == id }) {
                    let notice = try await keep(item, from: inbox, library: library, read: read,
                                                pictureFetch: pictureFetch, current: {
                        workspace.jobs === jobs && jobs.service.permits(library.location) && !Task.isCancelled
                    })
                    if let notice {
                        jobs.log.insert(item.title + " · " + notice, at: 0)
                        jobs.importSummary = notice
                    }
                }
                // It is in the library now, also when that one was closed meanwhile.
                try inbox.remove(item.id)
                guard jobs.service.permits(library.location), workspace.jobs === jobs else { return }
                let fresh = try await LocalLibrary.load(LocalLibrary.scan(library.location), replacing: workspace.local ?? library)
                guard workspace.jobs === jobs else { return }
                workspace.reload(fresh)
            } catch {
                failed.insert(item.id)
                jobs.log.insert("分享的「\(item.title)」没有收录：" + error.localizedDescription, at: 0)
                jobs.importSummary = "有分享的内容没有收录，下次打开 Spark 时再试。"
            }
        }
    }

    private static func keep(_ item: InboxItem, from inbox: InboxFolder, library: LocalLibrary,
                             read: @MainActor (URL) async throws -> WebCapture.ArchivePage,
                             pictureFetch: OfflineCapture.PictureFetch, current: () -> Bool) async throws -> String? {
        let url = item.address.flatMap(URL.init(string:))
        var host = url?.host() ?? ""
        var notice: String?
        var files = [(file: InboxItem.File, asset: OfflineCapture.Asset)]()
        for file in item.files {
            guard let data = inbox.data(file, of: item.id) else { throw LibraryWriter.Failure("「\(file.name)」读不出来。") }
            files.append((file, OfflineCapture.Asset(data: data, ext: URL(filePath: file.name).pathExtension.lowercased())))
        }
        // A PDF alone, or the address of one, is a paper.
        var isPaper = item.address == nil && item.text.isEmpty && files.count == 1 && files[0].asset.ext == "pdf"
            || item.text.isEmpty && files.isEmpty && url.map(LinkIntake.isPaper) == true

        var parts = [String](), title = item.title, pdf = files.first?.asset
        var link = item.address ?? ""
        if isPaper, let url {
            // One that cannot be fetched is kept as its address.
            var file: OfflineCapture.Asset?, address = url
            for _ in 0..<4 where file == nil {
                do { file = try await OfflineCapture.download(address, type: "application/pdf", limit: 50_000_000) }
                catch let moved as MediaMoved { address = moved.url }
                catch { break }
            }
            pdf = file
            if file == nil { notice = "已保留链接，未取到 PDF。"; parts.append("原网页：\(link)\n\n没有取到 PDF。") }
        }
        if isPaper, let asset = pdf {
            // The file is kept also when no words come out of it.
            let paper = try? await Task.detached { try OfflineCapture.paper(asset) }.value
            // The name of the file or of the host is no title.
            if let found = paper?.0, !found.isEmpty, DefaultTitle.standsFor(link, title) || title == item.files.first?.name || title == "未命名" { title = found }
            parts.append(paper?.1 ?? "没有从这个 PDF 取出文字，请看原文件。")
        }

        var page: WebCapture.Page?
        if !isPaper, let url, item.text.isEmpty, files.isEmpty {
            // A page that cannot be read is still kept as its address, so nothing that was shared is lost.
            let archived = try? await read(url)
            guard current() else { throw CancellationError() }
            page = archived?.page
            if let page {
                if archived?.isPaper == true {
                    isPaper = true
                    pdf = archived?.pdf
                }
                if DefaultTitle.standsFor(link, title) || title == "未命名", !page.title.isEmpty { title = page.title }
                link = page.url.absoluteString
                parts.append(page.markdown)
            } else {
                notice = "已保留链接，未读到正文。"
                parts.append("原网页：\(link)\n\n没有读到正文。")
            }
        }
        if !isPaper, !item.text.isEmpty {
            parts.append(item.address == nil ? item.text : item.text.split(separator: "\n", omittingEmptySubsequences: false).map { "> " + $0 }.joined(separator: "\n"))
        }

        guard current() else { throw CancellationError() }
        let weChat = !isPaper && url.flatMap(SitePages.articleURL) != nil
        let post = !isPaper && url.map(SitePages.isPost) == true
        if weChat || post, let page, !page.author.isEmpty { host = page.author }
        let kind = isPaper ? "论文" : "剪藏"
        let destination = LibraryWriter.archiveDestination(library, kind: kind, title: title, source: host,
                                                           date: LibraryWriter.contentDay(page?.published ?? ""))
        var front = ["spark_id: \(item.id.uuidString.lowercased())"]
        if item.later == true { front.append("later: true") }
        if !item.remark.isEmpty { front.append("note: " + String(decoding: (try? JSONEncoder().encode(item.remark)) ?? Data(), as: UTF8.self)) }
        if isPaper, let asset = pdf {
            front.append("pdf: " + (try OfflineCapture.storeAttachment(asset, title: title, at: destination.path, library: library)))
        } else {
            for (file, asset) in files {
                if asset.ext == "pdf" || LibraryAsset.types[asset.ext]?.hasPrefix("video/") == true {
                    let path = try OfflineCapture.storeAttachment(asset, title: file.name, at: destination.path, library: library)
                    parts.append("[\(file.name.replacingOccurrences(of: "]", with: " "))](<\(path)>)")
                } else {
                    try OfflineCapture.store(asset, at: destination.path, library: library)
                    parts.append("![](\(asset.name))")
                }
            }
        }
        var text = LibraryWriter.document(title, kind: kind, source: host, body: parts.joined(separator: "\n\n"), link: link,
                                          published: page?.published ?? "")
        if let page, (weChat && SitePages.articleURL(page.url) != nil) || (post && SitePages.isPost(page.url)) {
            let pictures = try await OfflineCapture.images(in: text, origin: page.url, path: destination.path,
                                                         library: library, fetch: pictureFetch)
            text = pictures.text
            notice = pictures.notice
        }
        guard current() else { throw CancellationError() }
        // The same name every time, so the same thing is never kept twice.
        if let line = text.range(of: #"spark_id: [0-9a-f-]+"#, options: .regularExpression) { text.replaceSubrange(line, with: front.joined(separator: "\n")) }
        _ = try destination.create(text)
        return notice
    }
}

/// Looks for what was shared when the window appears, when Spark comes to the front, and when the folder changes.
struct ShareWatch: ViewModifier {
    let session: LibrarySession
    @Environment(ReaderPreferences.self) private var prefs
    @Environment(\.scenePhase) private var phase
    @State private var watcher: DispatchSourceFileSystemObject?

    func body(content: Content) -> some View {
        if MediaWindowCheck.requested { content } else {
            content
                .onAppear {
                    prepare()
                    watch()
                }
                .onDisappear {
                    watcher?.cancel()
                    watcher = nil
                }
                .onChange(of: prefs.palette) { prepare() }
                .onChange(of: phase) { if phase == .active { take() } }
                .onChange(of: session.workspace.local?.location) { take() }
                .onChange(of: session.workspace.jobs?.busy) { take() }
        }
    }

    private func prepare() {
        ShareImport.prepare(palette: Palette(rawValue: prefs.palette.rawValue) ?? .cloud)
    }

    private func take() { Task { await ShareImport.run(session.workspace) } }

    private func watch() {
        guard watcher == nil, let inbox = ShareImport.inbox else { return }
        let descriptor = open(inbox.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: .write, queue: .main)
        source.setEventHandler { MainActor.assumeIsolated { take() } }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        watcher = source
        take()
    }
}
