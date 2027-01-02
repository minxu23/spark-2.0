import Foundation
import SparkMobile

/// What is done with one article of a batch, with the same steps as on the Mac itself.
@MainActor final class PersonalBatchWork {
    /// What reaches outside the library. A test gives stand-ins, so that nothing is fetched and no model is asked.
    struct Tools {
        var read: @MainActor (URL) async throws -> WebCapture.ArchivePage = { try await WebCapture().readForArchive($0) }
        var pictureFetch: OfflineCapture.PictureFetch = OfflineCapture.download
        var subtitles: @Sendable (URL) async throws -> CaptionTimeline = OfflineCapture.timedSubtitles
        /// Writes what a saved transcript still lacks: translation and summary.
        var finish: @MainActor (LocalLibrary, String, String, ModelConnection, URL?) async throws -> Void = { library, path, original, target, root in
            try await EpisodeWriter.completeSummary(library: library, path: path, original: original, model: target.model,
                                                    translationRoot: root, approvedCloud: target.provider == .local ? nil : target)
        }
        var entries: @MainActor (Subscription, LocalLibrary) async throws -> [FeedParser.Entry] = { try await FeedSource.entries($0, library: $1) }
        var summarize: @MainActor (ArticleSummaryInput, ContentProcessing.Document, LocalLibrary, ModelConnection,
                                   @escaping @MainActor @Sendable () throws -> Void) async throws -> String = { input, document, library, selected, check in
            try await ContentProcessing.articleSummary(input, doc: document, library: library, selected: selected,
                                                       approval: selected.provider == .local ? nil : selected, check: check) { _ in }
        }
    }

    private let defaults: UserDefaults
    private let tools: Tools
    /// A list is read once for the many episodes that are chosen from it.
    private var lists = [URL: (read: Date, entries: [FeedParser.Entry])]()
    private var last: LocalLibrary?

    init(defaults: UserDefaults, tools: Tools = Tools()) { (self.defaults, self.tools) = (defaults, tools) }

    /// The models that texts of a library would go to now.
    static func conditions(_ location: LibraryLocation, defaults: UserDefaults, library: String) -> BatchTask.Conditions {
        let jobs = LibraryJobs(location, defaults: defaults)
        func name(_ role: ModelRole) -> String {
            let target = jobs.target(role)
            guard !target.model.isEmpty else { return "" }
            // The same name at another server sends the texts somewhere else.
            let server = target.base.isEmpty ? "" : " · " + (URL(string: target.base).map { ($0.host ?? "") + ($0.port.map { ":\($0)" } ?? "") + $0.path } ?? target.base)
            return target.provider.rawValue + " · " + target.model + server
        }
        return .init(library: library, episodeModel: name(.episode), articleModel: name(.quality))
    }

    func perform(_ item: BatchTask.Item, _ action: BatchTask.Action, _ location: LibraryLocation) async -> PersonalBatches.Outcome {
        // A window that shows this library and is at work goes first.
        guard ServiceExit.jobs.allObjects.allSatisfy({ $0.service.location != location || !$0.busy }) else { return .busy }
        guard let url = URL(string: item.link) else { return .failed("链接无法读取。") }
        let jobs = LibraryJobs(location, defaults: defaults)
        guard jobs.accepts(location) else { return .busy }
        do {
            let library = try await load(location)
            if let video = item.video {
                return try await episode(item, video: video, url: url, action, jobs: jobs, library: library)
            }
            if let audio = item.audio, let address = item.feed.flatMap(URL.init) {
                return try await sound(item, audio: audio, address: address, action, jobs: jobs, library: library)
            }
            return try await page(item, url: url, action, jobs: jobs, library: library)
        } catch is Busy {
            return .busy
        } catch {
            return Self.outcome(of: error, item.title)
        }
    }

    /// Which failures pass by themselves.
    static func outcome(of error: any Error, _ title: String) -> PersonalBatches.Outcome {
        let note = title + "：" + ((error as? LocalizedError)?.errorDescription ?? "没有完成。")
        if let failure = error as? LibraryWriter.Failure {
            if failure.pauseYouTube { return .youtube }
            if failure.isTransient || failure.sourceIssue == .unavailable || failure.sourceIssue == .pending { return .again(note) }
        }
        if let failure = error as? URLError, ![.badURL, .unsupportedURL, .dataLengthExceedsMaximum].contains(failure.code) {
            return .again(title + "：网络不通，稍后再试。")
        }
        if error is CancellationError { return .again("已停止。") }
        return .failed(note)
    }

    /// A model that charges may have done the work although no answer came. Such a request is not repeated by itself:
    /// the item is noted as not done, and can be asked for anew.
    static func paidOutcome(of error: any Error, _ title: String) -> PersonalBatches.Outcome {
        let unsent: [URLError.Code] = [.cancelled, .notConnectedToInternet, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .secureConnectionFailed]
        let unanswered = (error as? URLError).map { !unsent.contains($0.code) } ?? false
        let broke = (error as? LibraryWriter.Failure).map { $0.isTransient && $0.errorDescription?.hasPrefix("HTTP 429") != true } ?? false
        guard unanswered || broke else { return outcome(of: error, title) }
        let reason = (error as? LibraryWriter.Failure)?.errorDescription ?? "模型没有回应。"
        return .failed(title + "：" + reason + "可能已经计费，没有自动重发。")
    }

    private struct Busy: Error {}

    /// The library is held only while something is written into it, never while a page, a caption or a model is waited for.
    private func locked<T>(_ location: LibraryLocation, _ body: () async throws -> T) async throws -> T {
        let folder = open(location.folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard folder >= 0 else { throw Busy() }
        defer { close(folder) }
        guard flock(folder, LOCK_EX | LOCK_NB) == 0 else { throw Busy() }
        try Task.checkCancellation()
        return try await body()
    }

    /// Only what changed since the last article is read again.
    private func load(_ location: LibraryLocation) async throws -> LocalLibrary {
        let old = last?.location == location ? last : nil
        let library = try await LocalLibrary.load(LocalLibrary.scan(location), replacing: old)
        last = library
        return library
    }

    private static func hasSummary(_ text: String) -> Bool {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        // The summary of an article is a line above its text, that of an episode is marked there or stands as a part of it.
        if lines.first == "---", lines.dropFirst().prefix(while: { $0 != "---" }).contains(where: {
            $0 == "spark_summary: complete" || $0.hasPrefix("tldr:") && $0.dropFirst(5).contains(where: { !" \"'".contains($0) })
        }) { return true }
        return ArticleSummaryInput.summarySection(lines) != nil
    }

    private func episode(_ item: BatchTask.Item, video: String, url: URL, _ action: BatchTask.Action,
                         jobs: LibraryJobs, library: LocalLibrary) async throws -> PersonalBatches.Outcome {
        let kind = item.kind == "会议" ? "会议" : "播客"
        let feed = Subscription(title: item.source.isEmpty ? item.title : item.source, kind: kind, url: url, format: "youtube")
        let topic = MeetingTopic(id: video, title: item.title)
        guard var row = try MeetingCollection.rows([topic], feed: feed, library: library)[video] else { return .failed(item.title + "：以前记为没有内容。") }
        let target = jobs.target(.episode), summarizes = action == .process
        var current = library
        /// Whether the file is there and has nothing of the episode yet.
        func isIntro(_ found: FeedResult, _ library: LocalLibrary) throws -> Bool {
            if found.selectable || library.records[found.path] == nil { return false }
            return try EpisodeContent(LibraryWriter.latest(library.location, path: found.path)) == .intro
        }
        // What only has the excerpt of a feed is not done, however it came here.
        if try row.selectable || isIntro(row, current), let address = row.url ?? URL(string: "https://www.youtube.com/watch?v=" + video) {
            // The words are fetched first, then written, and the model comes after, as when it is done in two goes on the Mac.
            let words = try await tools.subtitles(address)
            let isWhole: Bool? = try await locked(library.location) {
                let fresh = try await load(library.location)
                guard let found = try MeetingCollection.rows([topic], feed: feed, library: fresh)[video] else { return nil }
                let intro = try isIntro(found, fresh)
                guard found.selectable || intro else { return nil }
                return try await EpisodeWriter.save(found, feed: feed, library: fresh, mode: .subtitles, intro: intro, timedSubtitles: { _ in words })
            }
            guard isWhole != false else { return .failed(item.title + "：视频已保存，没有取到字幕。") }
            current = try await load(library.location)
            guard let saved = try MeetingCollection.rows([topic], feed: feed, library: current)[video] else { return .failed(item.title + "：以前记为没有内容。") }
            row = saved
        }
        // Of one that was there already, only a summary that is still missing is written.
        guard summarizes else { return .done }
        let original = try LibraryWriter.latest(current.location, path: row.path)
        guard EpisodeWriter.pendingSummary(original) else {
            // A short one is read as fast as its summary, so it is not given one.
            if original.contains("\nshort: true\n") { return .done }
            // Only one that has its summary counts as done. Anything else is said, not passed over.
            switch EpisodeContent(original) {
            case .summary: return .done
            case .intro: return .failed(item.title + "：这一篇只有简介，没有取到字幕，没有整理。")
            case .words, .unclear: return .failed(item.title + "：已在书架，但没有可续做的字幕稿，请在 Mac 上打开整理。")
            }
        }
        do { try await tools.finish(current, row.path, original, target, jobs.translationRoot) }
        catch is Busy { throw Busy() }
        catch { return target.provider == .local ? Self.outcome(of: error, item.title) : Self.paidOutcome(of: error, item.title) }
        return .done
    }

    /// An episode that is sound only is kept as a check of its list would keep it. Writing its words takes a transcription,
    /// which a batch does not start.
    private func sound(_ item: BatchTask.Item, audio: String, address: URL, _ action: BatchTask.Action,
                       jobs: LibraryJobs, library: LocalLibrary) async throws -> PersonalBatches.Outcome {
        let feed = jobs.subscriptions.first { $0.url == address }
            ?? Subscription(title: item.source.isEmpty ? item.title : item.source, kind: "播客", url: address)
        let entries: [FeedParser.Entry]
        if let known = lists[address], Date.now.timeIntervalSince(known.read) < 600 {
            entries = known.entries
        } else {
            entries = try await tools.entries(feed, library)
            lists[address] = (.now, entries)
        }
        let isIt: @Sendable (FeedParser.Entry) -> Bool = { entry in
            let whole = URL(string: entry.enclosure, relativeTo: feed.url)?.absoluteString
            return !entry.enclosure.isEmpty && [entry.enclosure, whole ?? ""].contains { BatchTask.Item.mark(ofSound: $0) == audio }
        }
        guard entries.contains(where: isIt) else { return .failed(item.title + "：订阅里已经没有这一期。") }
        _ = try await locked(library.location) {
            try await LocalTasks.update(feed, library: load(library.location), prepare: { $0.filter(isIt) }, read: { _, _ in entries })
        }
        return action == .collect ? .done : .kept(item.title + "：已收下。纯声音的节目要先有文字稿，请在 Mac 上打开这期整理。")
    }

    private struct AlreadyThere: Error {}

    /// The address that an article was saved with, also one that is not of https.
    private static func key(_ article: Article) -> String? {
        if let url = article.meta.episodeURL { return LinkIntake.pageKey(url) }
        guard let text = article.originals.values.first, text.hasPrefix("---\n") else { return nil }
        for line in text.split(separator: "\n").dropFirst().prefix(while: { $0 != "---" }) where line.hasPrefix("url: ") {
            let value = line.dropFirst(5)
            let address = (try? JSONDecoder().decode(String.self, from: Data(value.utf8))) ?? String(value)
            return URL(string: address).map(LinkIntake.pageKey)
        }
        return nil
    }

    private func page(_ item: BatchTask.Item, url: URL, _ action: BatchTask.Action,
                      jobs: LibraryJobs, library: LocalLibrary) async throws -> PersonalBatches.Outcome {
        let asked = LinkIntake.pageKey(url)
        var current = library, article = library.articles.first { Self.key($0) == asked }
        if article == nil {
            let filing = LinkFiling(kind: item.kind == "信息" || item.kind == "论文" ? item.kind : "剪藏", source: item.source)
            var kept = asked, there: Article?
            do {
                _ = try await jobs.collectPage(url, filing, library: library, read: { [tools] address in
                    let found = try await tools.read(address)
                    // A page that moved is saved under the address it moved to. It may be there from before.
                    kept = LinkIntake.pageKey(SitePages.articleURL(address) ?? found.page.url)
                    // Looked for again after the wait for the page: the person may have collected it meanwhile.
                    let fresh = try await load(library.location)
                    there = fresh.articles.first { Self.key($0) == kept || Self.key($0) == asked }
                    if there != nil { throw AlreadyThere() }
                    return found
                }, pictureFetch: tools.pictureFetch)
            } catch is AlreadyThere {}
            if let there {
                article = there
            } else {
                current = try await load(library.location)
                article = current.articles.first { Self.key($0) == kept }
            }
        }
        guard action == .process else { return .done }
        guard let article else { return .failed(item.title + "：收下了，但没有找到这篇，没有整理。") }
        let document = try ContentProcessing.Document(article)
        // One that has its summary is not paid for again.
        if Self.hasSummary(document.original) { return .done }
        guard let input = document.summaryInput(kind: article.processingKind) else { return .failed(item.title + "：正文不足，没有整理。") }
        let selected = jobs.target(.quality)
        let check: @MainActor @Sendable () throws -> Void = { [current] in
            try Task.checkCancellation()
            guard jobs.target(.quality) == selected,
                  try LibraryWriter.latest(current.location, path: document.path).utf8.elementsEqual(document.original.utf8)
            else { throw LibraryIssue.changed }
        }
        try check()
        let summary: String
        do { summary = try await tools.summarize(input, document, current, selected, check) }
        catch is Busy { throw Busy() }
        catch { return selected.provider == .local ? Self.outcome(of: error, item.title) : Self.paidOutcome(of: error, item.title) }
        try check()
        try LibraryWriter.write(current.location, path: document.path, text: document.updated(summary), expected: document.original,
                                beforePublish: { try check() })
        return .done
    }
}
