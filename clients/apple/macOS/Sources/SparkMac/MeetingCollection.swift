import Foundation
import SparkIngestion

extension Subscription {
    /// Not a subscription a person has. It only says where the sessions of a meeting belong.
    static func meeting(_ name: String, source: URL) -> Subscription {
        Subscription(title: name, kind: "会议", url: source, format: "youtube")
    }
}

extension MeetingTopic {
    fileprivate var entry: FeedParser.Entry {
        let day = place?.day ?? ""
        return .init(title: title, link: url.absoluteString, key: "yt:video:" + id,
                     published: day.wholeMatch(of: /\d{4}-\d{2}-\d{2}/) == nil ? "" : day,
                     duration: seconds > 0 ? String(seconds) : "")
    }
}

enum MeetingCollection {
    /// What the library already has of these sessions.
    static func rows(_ topics: [MeetingTopic], feed: Subscription, library: LocalLibrary) throws -> [String: FeedResult] {
        guard !topics.isEmpty else { return [:] }
        let found = try VideoRefresh(feed: feed, entries: topics.map(\.entry), previous: [], library: library, index: EpisodeIndex(library))
        return Dictionary(found.rows.compactMap { row in row.video.map { ($0, row) } }, uniquingKeysWith: { first, _ in first })
    }
}

extension MeetingCollection {
    /// The year that every session of a collection gets, so that they stay one meeting on the shelf. Empty when the name has it.
    static func year(_ topics: [MeetingTopic], name: String, known: String) -> String {
        guard name.firstMatch(of: /(?:19|20)[0-9]{2}/) == nil else { return "" }
        let years = topics.compactMap { $0.place?.day.firstMatch(of: /(?:19|20)[0-9]{2}/).map { String($0.0) } }
        return Dictionary(grouping: years) { $0 }.max { ($0.value.count, $1.key) < ($1.value.count, $0.key) }?.key ?? known
    }
}

extension LibraryJobs {
    /// Collects the chosen sessions of one meeting. `approval` is the model the person agreed to send the texts to.
    func collectMeeting(_ topics: [MeetingTopic], name: String, year known: String = "", source: URL, mode: EpisodeMode, workspace: Workspace, approval: ModelConnection?,
                        feed given: Subscription? = nil, summarizes: Bool = true,
                        brand: MeetingBrandSource? = nil,
                        done: @escaping @MainActor (_ failures: [String: String], _ collected: Set<String>) -> Void = { _, _ in },
                        subtitles: @escaping @Sendable (URL) async throws -> CaptionTimeline = OfflineCapture.timedSubtitles,
                        video: @escaping @Sendable (URL) async throws -> OfflineCapture.Asset = OfflineCapture.video) {
        guard let library = workspace.local, accepts(library.location), !topics.isEmpty else { return }
        let episode = target(.episode), root = translationRoot
        let cloud = summarizes && mode != .link && episode.provider != .local ? episode : nil
        guard cloud == approval else { importSummary = "模型已变化，请重新确认。"; return }
        guard cloud?.model.isEmpty != true else { importSummary = "请在「我的 → 助手与模型」填写节目整理的模型名称。"; return }
        let feed = given ?? .meeting(name, source: source)
        let year = feed.kind == "会议" ? MeetingCollection.year(topics, name: name, known: known) : "", dated = year.isEmpty ? "" : "year: \(year)\n"
        busy = true
        importSummary = ""
        importProgress = "正在核对资料库…"
        let board = board, run = board.begin(title: feed.kind + "收集 · " + name, canPause: false, items: topics.map { ($0.id, $0.title) })
        task = Task {
            var failures = [String: String](), collected = Set<String>(), outcome = BatchRun.State.stopped, why: String?
            defer {
                // What was refused before it started stays as it is said here.
                for (id, reason) in failures where board.runs.first(where: { $0.id == run })?.items.contains(where: { $0.id == id && $0.state == .waiting }) == true && outcome == .done {
                    board.end(id, of: run, .failed, reason: reason)
                }
                board.finish(run, Task.isCancelled ? .stopped : outcome, note: why)
            }
            defer {
                busy = false
                importProgress = ""
                task = nil
                done(failures, collected)
            }
            do {
                let folder = open(library.location.folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
                guard folder >= 0 else { throw LibraryIssue.changed }
                defer { close(folder) }
                guard flock(folder, LOCK_EX | LOCK_NB) == 0 else { throw LibraryWriter.Failure("资料库正在更新，请稍后重试。") }
                let fresh = try await LocalLibrary.load(LocalLibrary.scan(library.location), replacing: library)
                let rows = try MeetingCollection.rows(topics, feed: feed, library: fresh)
                var skipped = 0, paused = false
                for (index, topic) in topics.enumerated() {
                    if Task.isCancelled || !service.permits(fresh.location) || workspace.jobs !== self { break }
                    if paused { failures[topic.id] = "YouTube 已暂停，没有处理"; continue }
                    guard let row = rows[topic.id] else { failures[topic.id] = "1.0已把它记为没有内容"; continue }
                    guard row.selectable else { skipped += 1; collected.insert(topic.id); board.end(topic.id, of: run, .skipped, reason: "资料库里已有"); continue }
                    let meter = CostMeter()
                    board.start(topic.id, of: run, meter: meter)
                    defer {
                        if !Task.isCancelled { board.end(topic.id, of: run, failures[topic.id] == nil ? .done : .failed, reason: failures[topic.id]) }
                    }
                    let suffix = " \(index + 1) / \(topics.count)　" + topic.title
                    importProgress = "正在收录" + suffix
                    var reason: String?
                    do {
                        let complete = try await ModelUsage.$meter.withValue(meter) { try await EpisodeWriter.save(row, feed: feed, library: fresh, mode: mode, extraFields: dated + (topic.place?.fields ?? ""),
                            localModel: summarizes && episode.provider == .local ? episode.model : "", translationRoot: root, approvedCloud: cloud,
                            checkPodcastWrite: {
                                guard self.target(.episode) == episode else { throw LibraryIssue.changed }
                                try self.checkPodcastWrite(workspace, location: fresh.location, path: row.path)
                            }, progress: { [self] in importProgress = $0 + suffix; board.step($0, topic.id, of: run) }, captionFailure: { error in
                                paused = (error as? LibraryWriter.Failure)?.pauseYouTube == true
                                reason = error.localizedDescription
                            }, timedSubtitles: subtitles, video: video) }
                        collected.insert(topic.id)
                        if !complete { failures[topic.id] = "视频已保存，没有取到字幕" + (reason.map { "：" + $0 } ?? "") }
                    } catch {
                        if (error as? LibraryWriter.Failure)?.pauseYouTube == true { paused = true }
                        if let saved = try? LibraryWriter.latest(fresh.location, path: row.path), Subscription.ownsArchive(saved, video: topic.id),
                           EpisodeWriter.pendingSummary(saved) {
                            collected.insert(topic.id)
                            failures[topic.id] = "文字已保存，还没整理：" + EpisodeWriter.summaryFailure(error)
                        } else if !Task.isCancelled {
                            failures[topic.id] = (error as? LibraryWriter.Failure)?.errorDescription ?? (error as? NoCaptionTracks)?.errorDescription ?? "没能保存，请重试"
                        }
                    }
                }
                outcome = paused ? .paused : collected.union(failures.keys).count < topics.count ? .stopped : .done
                if paused { why = "YouTube 要求暂停访问。" }
                importSummary = (Task.isCancelled ? "已停止 · " : "") + "\(name)：已收录\(collected.count - skipped) · 原来就有\(skipped) · 未完成\(failures.count)"
                log.insert(importSummary, at: 0)
                saveStatus()
                // Shows what was saved, also after stopping.
                let latest = try await Task { try await LocalLibrary.load(LocalLibrary.scan(fresh.location), replacing: fresh) }.value
                if workspace.jobs === self, workspace.local?.location == latest.location {
                    workspace.reload(latest)
                    if let brand, !Task.isCancelled {
                        let saved = Set(collected.compactMap { rows[$0]?.path })
                        if let article = latest.articles.first(where: { item in
                            item.kind == "会议" && item.documents.contains { saved.contains($0.path) }
                        }) {
                            workspace.catalog.registerMeetingBrand(brand, for: article.seriesName)
                        }
                    }
                }
            } catch {
                importSummary = (error as? LibraryWriter.Failure)?.errorDescription ?? (feed.kind + "没有收录完成，请刷新书架后重试。")
                why = importSummary
            }
        }
    }
}

/// One text about a whole meeting, made from the summaries of its sessions.
struct MeetingSummary: Sendable {
    struct Topic: Sendable, Identifiable, Equatable { let id, title, path, material: String }

    let name: String
    let topics: [Topic]
    /// What the shelf goes by, so that the summary stands with its sessions.
    var series = "", year = ""

    static let mark = "spark_meeting_summary"

    static func isSummary(_ article: Article) -> Bool { article.meta.agendaOrder == 0 }

    /// How much text one request takes, and the number of sessions that still leaves something of each.
    static func room(_ target: ModelConnection) -> (text: Int, topics: Int) { target.provider == .local ? (4200, 40) : (18_000, 150) }

    static func topic(_ article: Article) -> Topic? {
        guard !isSummary(article), let document = article.documents.first(where: { article.originals[$0.path] != nil }) ?? article.documents.first else { return nil }
        let text = article.originals[document.path] ?? document.markdown
        // The part a model wrote about the session, without the times and links in it.
        var part = ""
        for heading in ["## 单集小结", "## 内容摘要", "## 摘要", "## 小结", "## 核心结论"] {
            guard let start = text.range(of: "\n" + heading) else { continue }
            let rest = text[start.upperBound...].drop { $0 != "\n" }
            part = String(rest[..<(rest.range(of: "\n## ")?.lowerBound ?? rest.endIndex)])
            break
        }
        if part.isEmpty { part = article.summary }
        let clean = part.replacing(/!?\[([^\]\n]*)\]\((?:<[^>\n]*>|[^)\n]*)\)/) { String($0.1) }.replacing(/(?m)^[#>\s*-]+|\*\*/, with: " ")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !clean.isEmpty else { return nil }
        return Topic(id: article.id, title: article.title, path: document.path, material: clean)
    }

    /// The same words are sent for both questions.
    func material(_ limit: Int) -> String {
        // Long titles may not take the room of the summaries.
        let title = min(120, max(8, limit / max(1, topics.count) * 2 / 5))
        let heads = topics.enumerated().map { "【\($0.offset + 1)】" + $0.element.title.prefix(title) + "\n" }
        let room = max(0, limit - heads.reduce(0) { $0 + $1.count + 1 }) / max(1, topics.count)
        return zip(heads, topics).map { $0 + $1.material.prefix(room) }.joined(separator: "\n")
    }

    // MARK: - Answer

    struct Overview: Decodable {
        struct Trend: Decodable { let title, text: String, topics: [Int]? }
        let overview: [String], trends: [Trend]
    }
    struct Views: Decodable {
        struct Talk: Decodable { let id: Int, why: String }
        struct Theme: Decodable { let name, text: String, topics: [Int]? }
        let talks: [Talk], themes: [Theme]
    }

    static let first = """
        你是大会内容主编。材料是一场大会各议题的编号、标题和小结。用简体中文写大会概览和主要趋势，只依据材料，不补充外部事实，保留专名和关键数字。
        输出 JSON 对象：overview 是 3 至 5 段文字的数组，说明主题、议题构成和从编排能看出的思路；\
        trends 是 5 至 10 项的数组，每项有 title、text（2 至 3 句，说明趋势、支撑它的议题和影响）和 topics（相关议题编号的数组）。
        """
    static let second = """
        你是大会内容主编。材料是一场大会各议题的编号、标题和小结。用简体中文挑选演讲并按主题分组，只依据材料，不补充外部事实。
        输出 JSON 对象：talks 是 5 至 12 项的数组，每项有 id（议题编号）和 why（2 至 3 句，讲了什么、为什么值得关注）；\
        themes 是 3 至 8 项的数组，每项有 name、text（一段话，这组议题共同关心的问题、联系或分歧）和 topics（议题编号的数组）。
        """

    static func decode<T: Decodable>(_ type: T.Type, _ text: String) throws -> T {
        do { return try JSONDecoder().decode(type, from: Data(ModelConnection.unwrapJSON(text).utf8)) } catch {
            throw LibraryWriter.Failure("模型返回的大会总结不完整，请重试，或换一个报告模型。")
        }
    }

    /// Links from the summary to the notes of the sessions. Numbers the material does not have are dropped.
    func markdown(_ overview: Overview, _ views: Views, at path: String, model: String, date: Date = Date()) throws -> String {
        func line(_ text: String) -> String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ").replacing(/^[#>\-*\s]+/, with: "") }
        func link(_ number: Int) -> String? {
            guard topics.indices.contains(number - 1) else { return nil }
            let topic = topics[number - 1]
            let title = topic.title.replacing("[", with: "［").replacing("]", with: "］")
            return "[\(title)](<\(Self.relative(topic.path, from: path))>)"
        }
        func links(_ numbers: [Int]?) -> [String] {
            var seen = Set<Int>()
            return (numbers ?? []).filter { seen.insert($0).inserted }.compactMap(link)
        }
        let paragraphs = overview.overview.map(line).filter { !$0.isEmpty }
        let trends = overview.trends.filter { !line($0.text).isEmpty }
        let themes = views.themes.filter { !links($0.topics).isEmpty }
        guard !paragraphs.isEmpty, !trends.isEmpty, !themes.isEmpty else {
            throw LibraryWriter.Failure("模型返回的大会总结缺少概览、趋势或主题，请重试，或换一个报告模型。")
        }
        var blocks = ["## 大会概览"] + paragraphs + ["## 主要趋势与共识"]
        for trend in trends {
            let from = links(trend.topics)
            blocks.append("**\(line(trend.title))**　" + line(trend.text) + (from.isEmpty ? "" : "\n\n相关议题：" + from.joined(separator: "、")))
        }
        let talks = views.talks.compactMap { talk in link(talk.id).map { "- \($0)：" + line(talk.why) } }
        if !talks.isEmpty { blocks += ["## 值得关注的演讲", talks.joined(separator: "\n")] }
        blocks.append("## 分主题看点")
        for theme in themes { blocks += ["### " + line(theme.name), line(theme.text), links(theme.topics).map { "- " + $0 }.joined(separator: "\n")] }
        let day = date.formatted(.iso8601.year().month().day())
        blocks.append("> 依据\(topics.count)个议题的小结生成，模型 \(model)，\(day)。没有逐字核对原文。")
        return blocks.joined(separator: "\n\n")
    }

    static func relative(_ path: String, from source: String) -> String {
        var to = path.split(separator: "/").map(String.init), from = source.split(separator: "/").dropLast().map(String.init)
        while let left = to.first, to.count > 1, left == from.first { to.removeFirst(); from.removeFirst() }
        return (from.map { _ in ".." } + to).joined(separator: "/").replacing("%", with: "%25").replacing("<", with: "%3C")
            .replacing(">", with: "%3E").replacing("#", with: "%23").replacing("?", with: "%3F")
    }

    /// The folder of the meeting itself, above `transcripts` and `speech`.
    static func folder(_ topics: [Topic]) -> String? {
        let folders = topics.map { topic -> String in
            let folder = (topic.path as NSString).deletingLastPathComponent
            return ["transcripts", "speech"].contains((folder as NSString).lastPathComponent) ? (folder as NSString).deletingLastPathComponent : folder
        }
        return Dictionary(grouping: folders) { $0 }.max { ($0.value.count, $1.key) < ($1.value.count, $0.key) }?.key
    }

    // MARK: - File

    private static func split(_ text: String) -> (seal: String?, body: Substring) {
        guard text.hasPrefix("---\n"), let end = text.range(of: "\n---\n") else { return (nil, text[...]) }
        let seal = text[..<end.lowerBound].split(separator: "\n").first { $0.hasPrefix(mark + ": ") }?.dropFirst(mark.count + 2)
        return (seal.map(String.init), text[end.upperBound...])
    }

    func file(_ title: String, body: String) -> String {
        let text = LibraryWriter.document(title, kind: "会议", source: name, body: body)
        let family = series.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return "---\nagenda_order: 0\n" + (family.isEmpty ? "" : "series: \(family)\n") + (year.isEmpty ? "" : "year: \(year)\n") + "\(Self.mark): \(LibraryWriter.hash(String(Self.split(text).body)))\n" + text.dropFirst(4)
    }

    /// True while nobody changed the text after it was made.
    static func untouched(_ text: String) -> Bool {
        let parts = split(text)
        return parts.seal == LibraryWriter.hash(String(parts.body))
    }

    private func isEarlier(_ file: String, dated: String, old: String) -> Bool {
        guard file.hasSuffix(".md") else { return false }
        var stem = file.dropLast(3)
        if stem.hasPrefix(old), stem.dropFirst(old.count).wholeMatch(of: /( [0-9]{1,2})?/) != nil { return true }
        guard stem.prefix(9).wholeMatch(of: /[0-9]{8}_/) != nil else { return false }
        stem = stem.dropFirst(9)
        return stem.hasPrefix(dated) && stem.dropFirst(dated.count).wholeMatch(of: /(_[0-9]{1,2}|（[^（）]*）)?/) != nil
    }

    /// Replaces an untouched summary. One with changes stays, and the new one goes beside it.
    func store(_ body: (String) throws -> String, folder: String, library: LocalLibrary, now: Date = Date(),
               replace: (String) -> Bool) throws -> String {
        // Several years of a meeting may share one folder.
        // A long name is shortened before the year, so that two years never share one file name.
        let short = String(String.UnicodeScalarView(name.unicodeScalars.prefix(48)))
        let title = "大会总结：" + short + (year.isEmpty || short.contains(year) ? "" : " " + year)
        let stem = LibraryWriter.datedArchiveStem(title, day: LibraryWriter.dayStamp(now))
        let dated = String(stem.dropFirst(9)), old = "大会总结" + (year.isEmpty || name.contains(year) ? "" : " " + year)
        // One made before, under the old name or the new one, is found and replaced in place.
        let there = (try? FileManager.default.contentsOfDirectory(atPath: library.location.folder.appendingPathComponent(folder).path)) ?? []
        for file in there.filter({ isEarlier($0, dated: dated, old: old) }).sorted() {
            let path = folder + "/" + file
            guard let text = try? LibraryWriter.latest(library.location, path: path), Self.untouched(text), replace(path) else { continue }
            try LibraryWriter.write(library.location, path: path, text: self.file(title, body: body(path)), expected: text)
            return path
        }
        for path in DistinctName.candidates(folder + "/" + stem, time: now, identity: UUID().uuidString) {
            guard !LibraryWriter.occupied(library.location, path) else { continue }
            try LibraryWriter.write(library.location, path: path, text: file(title, body: body(path)))
            return path
        }
        throw DistinctName.taken()
    }
}

extension LibraryJobs {
    /// The report model, asked for JSON.
    var meetingTarget: ModelConnection {
        let report = target(.report)
        return .init(provider: report.provider, model: report.model, podcast: true, base: report.base)
    }

    func summarizeMeeting(_ summary: MeetingSummary, workspace: Workspace, approval: ModelConnection?,
                          ask: (@Sendable (String, String) async throws -> String)? = nil,
                          done: @escaping @MainActor (Bool) -> Void = { _ in }) {
        guard let library = workspace.local, accepts(library.location) else { return }
        let target = meetingTarget, room = MeetingSummary.room(target)
        guard (target.provider == .local ? nil : target) == approval else { importSummary = "模型已变化，请重新确认。"; return }
        guard !target.model.isEmpty else { importSummary = "请在「我的 → 助手与模型」填写深度研究与报告的模型名称。"; return }
        guard summary.topics.count >= 2, summary.topics.count <= room.topics, let folder = MeetingSummary.folder(summary.topics) else {
            importSummary = "请选2至\(room.topics)个有小结的议题。"
            return
        }
        busy = true
        importSummary = ""
        task = tracked("大会总结", summary.name) { note in
            var saved = false
            defer {
                busy = false
                importProgress = ""
                task = nil
                done(saved)
            }
            do {
                let material = summary.material(room.text)
                @Sendable func answers(_ ask: (String, String) async throws -> String) async throws -> (MeetingSummary.Overview, MeetingSummary.Views) {
                    await MainActor.run { importProgress = "正在写大会概览与趋势" }
                    let overview = try MeetingSummary.decode(MeetingSummary.Overview.self, await ask(MeetingSummary.first, material))
                    try Task.checkCancellation()
                    await MainActor.run { importProgress = "正在挑选演讲并分主题" }
                    return (overview, try MeetingSummary.decode(MeetingSummary.Views.self, await ask(MeetingSummary.second, material)))
                }
                let result: (MeetingSummary.Overview, MeetingSummary.Views)
                if let ask { result = try await answers(ask) }
                else if target.provider == .local {
                    result = try await EpisodeNotes(material).processLocal(model: target.model, limit: 3000, json: true, operation: answers)
                } else { result = try await answers(target.generateJSON) }
                try Task.checkCancellation()
                guard workspace.jobs === self, service.permits(library.location), meetingTarget == target else { throw LibraryIssue.changed }
                let folderHandle = open(library.location.folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
                guard folderHandle >= 0 else { throw LibraryIssue.changed }
                defer { close(folderHandle) }
                guard flock(folderHandle, LOCK_EX | LOCK_NB) == 0 else { throw LibraryWriter.Failure("资料库正在更新，请稍后重试。") }
                let path = try summary.store({ try summary.markdown(result.0, result.1, at: $0, model: target.description) },
                    folder: folder, library: library, replace: { (try? self.checkPodcastWrite(workspace, location: library.location, path: $0)) != nil })
                saved = true
                importSummary = "已保存 " + (path as NSString).lastPathComponent
                let fresh = try await LocalLibrary.load(LocalLibrary.scan(library.location), replacing: library)
                if workspace.jobs === self { workspace.reload(fresh) }
            } catch {
                if !saved {
                    importSummary = Task.isCancelled ? "已停止，没有保存大会总结。" : "大会总结没有完成：" + error.localizedDescription
                    note.failure = importSummary
                }
            }
        }
    }
}
