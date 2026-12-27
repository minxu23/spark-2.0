import SwiftUI

/// Fetches in one go the pictures that Spark 1.0 named in its texts and never loaded. An article that is opened does
/// this for itself. It only adds files, and only when the person asks.
struct PictureBackfill: Sendable {
    struct Missing: Sendable {
        let path, article: String
        /// Nil when 1.0 kept no address for it.
        let picture: MissingPicture?
    }

    struct Line: Identifiable, Sendable {
        var article, reason: String
        var count = 1
        var id: String { article + "\n" + reason }
    }

    struct Report: Sendable {
        var found = 0, fetched = 0
        /// What is still missing, by article and reason.
        var left = [Line]()
        var isStopped = false

        mutating func leave(_ article: String, _ reason: String) {
            if let place = left.firstIndex(where: { $0.article == article && $0.reason == reason }) { left[place].count += 1 }
            else { left.append(.init(article: article, reason: reason)) }
        }
    }

    static let noAddress = "没有可用的原网址"
    static let stopped = "停止了，还没有取"

    /// Reads the tables of addresses, so call it away from the main thread.
    static func scan(_ library: LocalLibrary) -> [Missing] {
        var seen = Set<String>(), result = [Missing]()
        for article in library.articles {
            if Task.isCancelled { break }
            for document in article.documents {
                for reference in ArticlePicture.references(in: document.markdown) {
                    guard let path = LibraryAsset.resolve(reference.link, from: document.path), MissingPicture.isName(path),
                          library.asset(path) == nil, seen.insert(path).inserted else { continue }
                    result.append(.init(path: path, article: article.title, picture: MissingPicture(path, library: library)))
                }
            }
        }
        return result
    }

    static func run(_ missing: [Missing], load: @escaping MissingPicture.Load = MissingPicture.load,
                    permits: @escaping @MainActor @Sendable () -> Bool, progress: @MainActor (Int, Int) -> Void) async -> Report {
        var report = Report(found: missing.count)
        let reachable = missing.filter { $0.picture != nil }
        for one in missing where one.picture == nil { report.leave(one.article, noAddress) }
        await withTaskGroup(of: (String, String?).self) { group in
            var next = 0, done = 0
            func add() {
                guard next < reachable.count, !report.isStopped, !Task.isCancelled else { return }
                let one = reachable[next]
                next += 1
                group.addTask {
                    guard let picture = one.picture else { return (one.article, noAddress) }
                    do {
                        _ = try await picture.bytes(load: load, permits: permits)
                        return (one.article, nil)
                    } catch { return (one.article, reason(error)) }
                }
            }
            for _ in 0..<4 { add() }
            while let (article, failure) = await group.next() {
                done += 1
                if let failure { report.leave(article, failure) } else { report.fetched += 1 }
                // Stopped from outside, or writing is no longer allowed: the others need not be downloaded.
                if failure == stopped { report.isStopped = true; group.cancelAll() }
                await progress(done, reachable.count)
                add()
            }
            for one in reachable[next...] { report.leave(one.article, stopped) }
        }
        if Task.isCancelled { report.isStopped = true }
        return report
    }

    static func reason(_ error: Error) -> String {
        if error is CancellationError || (error as? URLError)?.code == .cancelled { return stopped }
        return switch (error as? URLError)?.code {
        case .dataLengthExceedsMaximum: "超过 \(MissingPicture.limit / 1024 / 1024) MB"
        case .badServerResponse, .badURL, .httpTooManyRedirects: "原网址打不开"
        case .some: "没有连上原网站，可以稍后再试"
        case nil: error is LibraryIssue ? "没有取到可用的图片，或没能存下" : "没有取到"
        }
    }
}

/// The part of 数据清理 that fetches missing pictures.
struct PictureBackfillSection: View {
    let workspace: Workspace
    let location: LibraryLocation
    /// Held by the sheet: a row of the form that scrolls away must not end the work.
    @Binding var work: Task<Void, Never>?
    @State private var progress = ""
    @State private var report: PictureBackfill.Report?

    private var ready: Bool { work == nil && workspace.jobs?.accepts(location) == true }

    var body: some View {
        Section("缺图") {
            Text("Spark 1.0 收录的有些图片只记了网址，打开那一篇时才下载。这里一次取回，只添加图片文件，不改文章。取图时图片所在的网站会收到请求。")
            HStack {
                Button("一次取回缺图", action: start).disabled(!ready).accessibilityIdentifier("pictures.fetch")
                if let work {
                    ProgressView().controlSize(.small)
                    Text(progress)
                    Spacer()
                    Button("停止") { work.cancel() }
                }
            }
            if let report, work == nil {
                Text(summary(report)).textSelection(.enabled).accessibilityIdentifier("pictures.summary")
                if !report.left.isEmpty {
                    DisclosureGroup("还缺的图片") {
                        ForEach(report.left) { line in
                            Text(verbatim: "\(line.article)：\(line.count) 张，\(line.reason)").font(.caption).textSelection(.enabled)
                        }
                    }
                }
            }
        }
    }

    private func summary(_ report: PictureBackfill.Report) -> String {
        guard report.found > 0 else { return report.isStopped ? "已停止。" : "没有缺图。" }
        let left = report.left.reduce(0) { $0 + $1.count }
        return (report.isStopped ? "已停止。" : "") + "缺 \(report.found) 张，取回 \(report.fetched) 张" + (left > 0 ? "，还缺 \(left) 张。" : "。")
    }

    private func start() {
        guard ready, let jobs = workspace.jobs, let library = workspace.local else { return }
        report = nil
        progress = "正在查找缺图…"
        // Holds the library, so that no cleanup moves pictures meanwhile.
        jobs.busy = true
        work = Task {
            let scanning = Task.detached(priority: .userInitiated) { PictureBackfill.scan(library) }
            let missing = await withTaskCancellationHandler { await scanning.value } onCancel: { scanning.cancel() }
            report = Task.isCancelled ? .init(isStopped: true) : await PictureBackfill.run(missing, permits: { [weak workspace, location] in
                jobs.service.permits(location) && workspace?.jobs === jobs
            }) { done, total in progress = "正在取图 \(done) / \(total)" }
            jobs.busy = false
            work = nil
        }
    }
}
