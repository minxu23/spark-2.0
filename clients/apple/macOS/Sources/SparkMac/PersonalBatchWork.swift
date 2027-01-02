import Foundation
import SparkMobile

/// What is done with one article of a batch, with the same steps as on the Mac itself.
@MainActor enum PersonalBatchWork {
    /// The models that texts of a library would go to now.
    static func conditions(_ location: LibraryLocation, defaults: UserDefaults, library: String) -> BatchTask.Conditions {
        let jobs = LibraryJobs(location, defaults: defaults)
        func name(_ role: ModelRole) -> String {
            let target = jobs.target(role)
            return target.model.isEmpty ? "" : target.provider.rawValue + " · " + target.model
        }
        return .init(library: library, episodeModel: name(.episode), articleModel: name(.quality))
    }

    static func perform(_ item: BatchTask.Item, _ action: BatchTask.Action, _ location: LibraryLocation,
                        defaults: UserDefaults) async -> PersonalBatches.Outcome {
        // A window that shows this library and is at work goes first.
        guard ServiceExit.jobs.allObjects.allSatisfy({ $0.service.location != location || !$0.busy }) else { return .later("Mac 正在收录或整理。") }
        guard let url = URL(string: item.link) else { return .failed("链接无法读取。") }
        let jobs = LibraryJobs(location, defaults: defaults)
        guard jobs.accepts(location) else { return .later("资料库现在打不开。") }
        let folder = open(location.folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard folder >= 0 else { return .later("资料库现在打不开。") }
        defer { close(folder) }
        guard flock(folder, LOCK_EX | LOCK_NB) == 0 else { return .later("资料库正在更新。") }
        do {
            let library = try await LocalLibrary.load(LocalLibrary.scan(location))
            if let video = item.video {
                return try await episode(item, video: video, url: url, action, jobs: jobs, library: library)
            }
            if let audio = item.audio, let address = item.feed.flatMap(URL.init) {
                return try await sound(item, audio: audio, address: address, action, jobs: jobs, library: library)
            }
            return try await page(item, url: url, action, jobs: jobs, library: library)
        } catch {
            if (error as? LibraryWriter.Failure)?.pauseYouTube == true { return .later("YouTube 要求暂停。") }
            if error is CancellationError { return .later("已停止。") }
            return .failed(item.title + "：" + ((error as? LocalizedError)?.errorDescription ?? "没有完成。"))
        }
    }

    private static func episode(_ item: BatchTask.Item, video: String, url: URL, _ action: BatchTask.Action,
                                jobs: LibraryJobs, library: LocalLibrary) async throws -> PersonalBatches.Outcome {
        let kind = item.kind == "会议" ? "会议" : "播客"
        let feed = Subscription(title: item.source.isEmpty ? item.title : item.source, kind: kind, url: url, format: "youtube")
        let topic = MeetingTopic(id: video, title: item.title)
        guard let row = try MeetingCollection.rows([topic], feed: feed, library: library)[video] else { return .failed(item.title + "：以前记为没有内容。") }
        let target = jobs.target(.episode), summarizes = action == .process
        let cloud = summarizes && target.provider != .local ? target : nil
        let local = summarizes && target.provider == .local ? target.model : ""
        if row.selectable {
            let isWhole = try await EpisodeWriter.save(row, feed: feed, library: library, mode: .subtitles, localModel: local,
                                                       translationRoot: jobs.translationRoot, approvedCloud: cloud)
            return isWhole || !summarizes ? .done : .failed(item.title + "：视频已保存，没有取到字幕。")
        }
        // It is on the shelf already. Only a summary that is still missing is written.
        guard summarizes else { return .done }
        let original = try LibraryWriter.latest(library.location, path: row.path)
        guard EpisodeWriter.pendingSummary(original) else {
            // Only one that has its summary counts as done. Anything else is said, not passed over.
            let hasSummary = ArticleSummaryInput.summarySection(original.split(separator: "\n", omittingEmptySubsequences: false)) != nil
            return hasSummary ? .done : .failed(item.title + "：已在书架，但没有可续做的字幕稿，请在 Mac 上打开整理。")
        }
        try await EpisodeWriter.completeSummary(library: library, path: row.path, original: original, model: target.model,
                                                translationRoot: jobs.translationRoot, approvedCloud: cloud)
        return .done
    }

    /// An episode that is sound only is kept as a check of its list would keep it. Writing its words takes a transcription,
    /// which a batch does not start.
    private static func sound(_ item: BatchTask.Item, audio: String, address: URL, _ action: BatchTask.Action,
                              jobs: LibraryJobs, library: LocalLibrary) async throws -> PersonalBatches.Outcome {
        let feed = jobs.subscriptions.first { $0.url == address }
            ?? Subscription(title: item.source.isEmpty ? item.title : item.source, kind: "播客", url: address)
        let entries = try await FeedSource.entries(feed, library: library)
        let isIt: @Sendable (FeedParser.Entry) -> Bool = { entry in
            let whole = URL(string: entry.enclosure, relativeTo: feed.url)?.absoluteString
            return !entry.enclosure.isEmpty && [entry.enclosure, whole ?? ""].contains { BatchTask.Item.mark(ofSound: $0) == audio }
        }
        guard entries.contains(where: isIt) else { return .failed(item.title + "：订阅里已经没有这一期。") }
        _ = try await LocalTasks.update(feed, library: library, prepare: { $0.filter(isIt) }, read: { _, _ in entries })
        return action == .collect ? .done : .failed(item.title + "：已收下。纯声音的节目要先有文字稿，请在 Mac 上打开这期整理。")
    }

    private static func page(_ item: BatchTask.Item, url: URL, _ action: BatchTask.Action,
                             jobs: LibraryJobs, library: LocalLibrary) async throws -> PersonalBatches.Outcome {
        let key = LinkIntake.pageKey(url)
        func find(_ library: LocalLibrary) -> Article? {
            library.articles.first { $0.meta.episodeURL.map(LinkIntake.pageKey) == key }
        }
        var current = library, article = find(library)
        if article == nil {
            let filing = LinkFiling(kind: item.kind == "信息" || item.kind == "论文" ? item.kind : "剪藏", source: item.source)
            _ = try await jobs.collectPage(url, filing, library: library, read: { try await WebCapture().readForArchive($0) },
                                           pictureFetch: OfflineCapture.download)
            current = try await LocalLibrary.load(LocalLibrary.scan(library.location), replacing: library)
            article = find(current)
        }
        guard action == .process else { return .done }
        guard let article else { return .failed(item.title + "：收下了，但没有找到这篇，没有整理。") }
        let document = try ContentProcessing.Document(article)
        // One that has its summary is not paid for again.
        if ArticleSummaryInput.summarySection(document.body.split(separator: "\n", omittingEmptySubsequences: false)) != nil { return .done }
        guard let input = document.summaryInput(kind: article.processingKind) else { return .failed(item.title + "：正文不足，没有整理。") }
        let selected = jobs.target(.quality)
        let check: @MainActor @Sendable () throws -> Void = {
            try Task.checkCancellation()
            guard jobs.target(.quality) == selected,
                  try LibraryWriter.latest(current.location, path: document.path).utf8.elementsEqual(document.original.utf8)
            else { throw LibraryIssue.changed }
        }
        try check()
        let summary = try await ContentProcessing.articleSummary(input, doc: document, library: current, selected: selected,
                                                                 approval: selected.provider == .local ? nil : selected, check: check) { _ in }
        try check()
        try LibraryWriter.write(current.location, path: document.path, text: document.updated(summary), expected: document.original,
                                beforePublish: { try check() })
        return .done
    }
}
