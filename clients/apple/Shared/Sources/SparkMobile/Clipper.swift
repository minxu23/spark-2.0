import Foundation
import Observation
import SparkCapture
import SparkCore
import WebKit

/// Reads the text of collected web pages and PDFs into the library of this phone, one after the other.
/// Without a network they wait. A page that refuses says why, and the person may ask again.
@MainActor @Observable public final class Clipper {
    public struct Page: Sendable {
        let title, text: String
        var facts = ArticleFacts()
        /// For a paper, which is no ordinary collected page.
        var category: String?
        /// Files that belong to it, such as the PDF of a paper.
        var files = [(name: String, data: Data)]()
    }

    public typealias Read = @MainActor (URL) async throws -> Page

    public enum State: Sendable, Equatable {
        case reading, waiting
        case failed(String)
    }

    public typealias WebRead = @MainActor (URL) async throws -> WebCapture.Page

    nonisolated static let noLoad: Subscriptions.Load = { _ in throw URLError(.notConnectedToInternet) }

    private nonisolated static let noWeb: WebRead = { _ in throw URLError(.notConnectedToInternet) }
    private nonisolated static let noLook: SitePages.Look = { _, _, _ in throw URLError(.notConnectedToInternet) }
    private nonisolated static let web: WebRead = { try await WebCapture().capture($0, requiresBody: true) }

    nonisolated static func fromWeb(_ page: WebCapture.Page) -> Page {
        Page(title: page.title, text: page.markdown, facts: ArticleFacts(author: ArticleFacts.name(page.author), published: ArticleFacts.moment(page.published)))
    }

    public nonisolated static let page: Read = { url in
        if let page = try await SitePages.read(url, load: FeedSource.network, capture: web) { return page }
        if let page = try await Paper.read(url, load: FeedSource.network, large: FeedSource.large, look: { try await web($0).markdown }) { return page }
        return fromWeb(try await web(url))
    }

    /// Mac collection shares the special readers and paper fallback with mobile.
    public static func captureForMac(_ url: URL, load injectedLoad: Subscriptions.Load? = nil, large injectedLarge: Subscriptions.Load? = nil,
                                     capture injectedCapture: WebRead? = nil, look injectedLook: SitePages.Look? = nil) async throws
        -> (page: WebCapture.Page, isPaper: Bool, pdf: Data?) {
        let injected = injectedLoad != nil || injectedLarge != nil || injectedCapture != nil || injectedLook != nil
        let load = injectedLoad ?? (injected ? noLoad : FeedSource.network)
        let large = injectedLarge ?? injectedLoad ?? (injected ? noLoad : FeedSource.large)
        let capture: WebRead
        if let injectedCapture { capture = injectedCapture }
        else if injected { capture = noWeb }
        else { capture = web }
        let look: SitePages.Look
        if let injectedLook { look = injectedLook }
        else if injected { look = noLook }
        else { look = PageLook.look }
        func paperResult(_ paper: Page) -> (page: WebCapture.Page, isPaper: Bool, pdf: Data?) {
            (SitePages.captured(paper, at: url), true, paper.files.first?.data)
        }
        if let page = try await SitePages.read(url, load: load, capture: capture, look: look) {
            return (SitePages.captured(page, at: SitePages.articleURL(url) ?? url), false, nil)
        }
        if let paper = try await Paper.read(url, load: load, large: large, keepLargePDF: true, look: { try await capture($0).markdown }) {
            return paperResult(paper)
        }

        let cover: WebCapture.Page
        do { cover = try await capture(url) } catch let failure as CaptureFailure {
            // HTTP failures and verification errors have their own types and stop here.
            guard let paper = try await Paper.follow(url, cover: nil, load: load, large: large, keepLargePDF: true, capture: capture) else { throw failure }
            return paperResult(paper)
        }
        if let paper = try await Paper.expand(cover, from: url, load: load, large: large, keepLargePDF: true, capture: capture) {
            return paperResult(paper)
        }
        return (cover, false, nil)
    }

    /// The original page as it reads now, for the screen alone. No service of others is asked for it, and nothing of it is stored.
    public static func glance(at url: URL, of item: ShelfItem) async throws -> (title: String, page: ReaderPage) {
        let found = try await WebCapture().capture(url, requiresBody: true)
        return (found.title, ReaderPage(glance: Page(title: found.title, text: found.markdown), of: item))
    }

    public nonisolated static func isVideo(_ address: URL) -> Bool { InboxItem.video(in: address.absoluteString) != nil }

    /// The address under which Spark may show a page itself. Nil for one of the home network and for a video, which are for the browser.
    public nonisolated static func inside(_ address: URL) -> URL? { isVideo(address) ? nil : FeedSource.encrypted(address) }

    /// Articles whose text is still missing.
    public private(set) var states = [String: State]()
    @ObservationIgnored weak var connection: Connection?
    @ObservationIgnored private let library: LocalLibrary
    @ObservationIgnored private let read: Read
    @ObservationIgnored private let load: Subscriptions.Load
    @ObservationIgnored private let large: Subscriptions.Load
    private let discoversPapers: Bool
    @ObservationIgnored private var running = false
    @ObservationIgnored private var again = false
    /// How often a page did not answer since Spark was opened.
    @ObservationIgnored private var tries = [String: Int]()
    /// Articles in a row that could not be opened. All of them are closed while the phone is locked.
    @ObservationIgnored private var closed = 0
    /// Articles whose pictures are on their way, and what came of it where some are missing.
    public private(set) var fetching = Set<String>()
    public private(set) var notes = [String: String]()
    @ObservationIgnored private let pictures: PagePictures
    @ObservationIgnored private var completed = Set<String>()
    /// What is being read now.
    @ObservationIgnored private var current: String?
    @ObservationIgnored private var isAway = false
    /// The articles that the person opened or asked for. The last one goes before the others.
    @ObservationIgnored private var wanted = [String]()

    init(library: LocalLibrary, read: Read?, load: Subscriptions.Load?) {
        let defaultLoad = read == nil ? FeedSource.network : Self.noLoad
        self.library = library
        self.read = read ?? Self.page
        self.load = load ?? defaultLoad
        large = load ?? (read == nil ? FeedSource.large : Self.noLoad)
        pictures = PagePictures(load: load ?? defaultLoad)
        discoversPapers = read == nil
    }

    /// Stores the pictures that an article still names on the web. Only the person asks for this,
    /// such as for an article of a subscription, whose pictures are not fetched on their own.
    public func fetchPictures(_ id: String) async {
        guard states[id] == nil, fetching.insert(id).inserted else { return }
        defer { fetching.remove(id) }
        notes[id] = nil
        do {
            guard let entry = try await library.entry(id), let whole = try await library.whole(id) else { return }
            let taken = await pictures.take(whole.body, of: entry.link, beside: entry.files, isNew: false, allowPageReload: false)
            guard !Task.isCancelled, !isAway else { return }
            if taken.text != whole.body {
                guard let rev = try await library.illustrate(id, over: entry.rev, text: taken.text, files: taken.files) else {
                    notes[id] = "这篇刚刚有改动，图片没有存下。请再试一次。"
                    return
                }
                await connection?.changed(.init(kind: .doc, id: id), title: entry.title, rev: rev)
            }
            notes[id] = taken.note
        } catch { notes[id] = "图片没有存下，请检查剩余空间后重试。" }
    }

    /// What the person clipped here should have its pictures. One more try when it is opened, once as long as Spark runs.
    /// An article of a subscription or from the Mac waits for the button.
    public func completePictures(_ id: String) async {
        guard let entry = try? await library.entry(id), entry.category == "剪藏", entry.feed == nil, entry.origin == nil, completed.insert(id).inserted else { return }
        await fetchPictures(id)
        // Each picture that is still missing says so itself.
        notes[id] = nil
    }

    /// Tells the screen why the text of this article is missing.
    public func look(_ id: String) async {
        guard states[id] != .reading, let page = try? await library.page(id) else {
            if states[id] != .reading { states[id] = nil }
            return
        }
        guard states[id] != .reading else { return }
        states[id] = switch page { case .waiting: .waiting; case .failed(_, let reason): .failed(reason) }
        if case .waiting(let address) = page {
            // Whoever collects a post is told first who learns of it. One from a subscription waits until the person has read that.
            if let url = URL(string: address), SitePages.isPost(url), (try? await library.entry(id))?.feed != nil { return }
            want(id)
            Task { await run() }
        }
    }

    /// The page to open for the person, when its site wants a proof before it shows the text.
    public func proof(for address: URL?) -> URL? {
        guard let address, let url = Self.inside(address), !Paper.isPDF(url), !SitePages.isPost(url),
              (url.port ?? 443) == 443 else { return nil }
        return url
    }

    /// Reads the text out of a page that the person opened. Returns why it could not be read.
    public func read(_ id: String, from view: WKWebView) async -> String? {
        guard states[id] != .reading else { return "正在读取这一篇，请稍等。" }
        do {
            let (address, before) = switch try await library.page(id) {
            case .waiting(let address): (address, State.waiting)
            case .failed(let address, let reason): (address, State.failed(reason))
            case nil: throw SitePages.Failure("这一篇不再等待正文，没有改动。")
            }
            guard let url = URL(string: address).flatMap(FeedSource.encrypted) else { throw SitePages.Failure("地址不对。") }
            guard let entry = try await library.entry(id), !entry.archived else {
                throw SitePages.Failure("文章已不可用，没有改动。")
            }
            states[id] = .reading
            do {
                let page: Page
                var embedded: [String: Data] = [:]
                if SitePages.site(of: url) == .redNote, let post = try await SitePages.read(view, for: url) {
                    page = post
                } else {
                    let snapshot = try await VisiblePage.extract(from: view, expected: url)
                    guard snapshot.kind == .article else {
                        throw SitePages.Failure(snapshot.kind == .selection ? "请取消选区后再保存全文。" : "尚未显示完整正文，请先登录、完成验证或展开全文。")
                    }
                    page = Page(title: snapshot.title, text: snapshot.text, facts: snapshot.facts)
                    embedded = snapshot.embedded
                }
                try await store(page, in: id, from: address, embedded: embedded, expectedRevision: entry.rev)
            } catch {
                states[id] = before
                throw error
            }
            return nil
        } catch { return (error as? SitePages.Failure)?.localizedDescription ?? "没有读到正文，等网页显示完再试。" }
    }

    /// Spark is no longer on the screen. The system ends such an app whenever it likes.
    public func leave() async {
        isAway = true
        if let current { await library.settle(current) }
    }

    public func comeBack() async {
        guard isAway else { return }
        isAway = false
        if let current { _ = await library.begin(current) }
    }

    private func want(_ id: String) { wanted = wanted.filter { $0 != id } + [id] }

    public func retry(_ id: String) async {
        want(id)
        try? await library.tryAgain(id)
        states[id] = .waiting
        tries[id] = nil
        await run()
    }

    /// Reads these first and returns when each has its text or has failed, such as before they are processed.
    /// It gives up when a minute passes without one more being done, and posts that wait to be opened are left.
    func readFirst(_ ids: [String]) async {
        let asked = Set(ids)
        let due = ((try? await library.waiting()) ?? []).filter { asked.contains($0.id) && (!$0.isFed || URL(string: $0.address).map(SitePages.isPost) != true) }.map(\.id)
        guard !due.isEmpty else { return }
        due.forEach(want)
        Task { await run() }
        var left = due.count, idle = 0
        while idle < 120 {
            // Without a network the run ends with pages still waiting.
            guard (try? await Task.sleep(for: .milliseconds(500))) != nil, running else { return }
            let now = due.count(where: wanted.contains)
            guard now > 0 else { return }
            (left, idle) = now < left ? (now, 0) : (left, idle + 1)
        }
    }

    public func run() async {
        guard !running else { again = true; return }
        (running, closed) = (true, 0)
        defer { running = false }
        repeat {
            again = false
            var rest = ((try? await library.waiting()) ?? []).filter { !$0.isFed || wanted.contains($0.id) || URL(string: $0.address).map(SitePages.isAskedFor) != true }.map { ($0.id, $0.address) }
            while !rest.isEmpty {
                guard !Task.isCancelled else { return }
                let (id, address) = rest.remove(at: wanted.reversed().lazy.compactMap { id in rest.firstIndex { $0.0 == id } }.first ?? 0)
                let mayRead = isAway ? true : await library.begin(id)
                current = id
                defer { current = nil }
                guard mayRead else {
                    await library.settle(id)
                    await fail(id, "读取这一篇时 Spark 两次意外关闭，先不再试。")
                    continue
                }
                let goesOn = await clip(id, address)
                await library.settle(id)
                if states[id] != .waiting { wanted.removeAll { $0 == id } }
                guard goesOn else { return }
            }
        } while again
    }

    private func store(_ page: Page, in id: String, from address: String, embedded: [String: Data] = [:], expectedRevision: Int? = nil) async throws {
        // A subscription brings many articles that nobody may open, so their pictures wait until the person asks.
        let entry = try await library.entry(id), known = entry?.files ?? []
        // A service takes no more than this for one article. The paper itself goes before the pictures of its web page.
        let file = page.files.first.flatMap { file in known.contains { $0.name == file.name } || known.reduce(file.data.count) { $0 + $1.size } > InboxFolder.maxBytes ? nil : file }
        let beside = known + (file.map { [.init(name: $0.name, digest: "", size: $0.data.count)] } ?? [])
        var pictures = pictures
        pictures.unwanted = RemovedPictures.known(in: library.root)
        var taken = if expectedRevision != nil {
            PagePictures.embedded(page.text, data: embedded, beside: beside, page: address)
        } else if entry?.feed == nil {
            await pictures.take(page.text, of: address, beside: beside, isNew: true)
        } else { PagePictures.Taken(text: page.text) }
        if let file {
            taken.text = "![[\(file.name)]]\n\n" + taken.text
            taken.files.append(file)
        }
        try Task.checkCancellation()
        guard let new = try await library.arrived(id, title: page.title, text: taken.text, facts: page.facts, category: page.category, files: taken.files, expectedRevision: expectedRevision) else {
            if expectedRevision != nil { throw SitePages.Failure("文章已变化，本次没有覆盖。") }
            states[id] = nil
            return
        }
        states[id] = nil
        notes[id] = taken.note
        await connection?.changed(.init(kind: .doc, id: id), title: new.title, rev: new.rev)
    }

    /// The words of a PDF that the person collected.
    private func words(of name: String, in id: String) async throws -> Page {
        guard let data = try await library.data(of: name, in: id) else { throw SitePages.Failure(Paper.locked) }
        let words = try await Paper.words(of: data)
        var page = Page(title: words.title.isEmpty ? Paper.title(file: name) : words.title, text: words.text, facts: await Paper.stamped(words, load: load))
        page.category = Paper.category
        return page
    }

    /// False when there is no network, so the others would only wait as well.
    private func clip(_ id: String, _ address: String) async -> Bool {
        states[id] = .reading
        do {
            let page: Page
            if let name = LocalLibrary.file(in: address) {
                page = try await words(of: name, in: id)
            } else {
                // Nor does a feed send Spark into the network at home.
                guard let url = URL(string: address).flatMap(FeedSource.encrypted) else { throw URLError(.badURL) }
                var canProbe = false
                if discoversPapers, !SitePages.isAskedFor(url) {
                    let isFed = try await library.entry(id)?.feed != nil
                    canProbe = !isFed || wanted.contains(id)
                }
                let cover: Page
                do { cover = try await read(url) } catch let refused as CaptureFailure {
                    // Only an explicitly opened page may lead to an unmarked PDF or a linked paper.
                    guard canProbe, let paper = try await Paper.follow(url, cover: nil, load: load, large: large, capture: Self.web) else { throw refused }
                    try await store(paper, in: id, from: address)
                    return true
                }
                if canProbe, cover.category == nil {
                    page = try await Paper.expand(SitePages.captured(cover, at: url), from: url, load: load, large: large, capture: Self.web) ?? cover
                } else {
                    page = cover
                }
            }
            try await store(page, in: id, from: address)
        } catch is LocalLibrary.Problem {
            states[id] = .waiting
            closed += 1
            return closed < 2
        } catch is CancellationError {
            states[id] = .waiting
            return false
        } catch {
            if Subscriptions.isOffline(error) {
                states[id] = .waiting
                return false
            }
            // A weak network looks like this. The others go on, and this one is asked again when Spark is opened.
            if let error = error as? URLError, [.networkConnectionLost, .timedOut, .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost].contains(error.code), tries[id, default: 0] < 2 {
                tries[id, default: 0] += 1
                states[id] = .waiting
                return true
            }
            // The same for a site that has too much to do.
            if (error as? Paper.Refused)?.isPassing == true, tries[id, default: 0] < 2 {
                tries[id, default: 0] += 1
                states[id] = .waiting
                return true
            }
            let reason = (error as? CapturePolicy.HTTPFailure)?.localizedDescription ?? (error as? CapturePolicy.Blocked)?.localizedDescription ?? (error as? Paper.Refused)?.localizedDescription ?? (error as? CaptureFailure)?.localizedDescription ?? (error as? SitePages.Failure)?.localizedDescription ?? "网页没有打开，请检查网络和地址后重试。"
            await fail(id, reason)
        }
        return true
    }

    private func fail(_ id: String, _ reason: String) async {
        let new = try? await library.missed(id, reason)
        states[id] = .failed(reason)
        if let new { await connection?.changed(.init(kind: .doc, id: id), title: new.title, rev: new.rev) }
    }
}
