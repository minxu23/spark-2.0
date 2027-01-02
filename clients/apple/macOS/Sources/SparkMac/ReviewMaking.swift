import Foundation
import SparkMobile

/// A report from the choice of its articles until it is saved.
@MainActor @Observable final class ReportDraft: Identifiable {
    enum Kind: String, CaseIterable {
        case reading = "阅读复盘", clips = "剪藏复盘", topic = "来龙去脉", claims = "观点检验", picked = "所选资料", long = "洞察长报告"

        static let offered: [Kind] = [.reading, .clips, .topic, .claims]
        var detail: String {
            switch self {
            case .reading: "一段时间的阅读与收获"
            case .clips: "剪藏文章的内容归纳"
            case .topic: "主题的演变过程"
            case .claims: "对过往判断的检验"
            case .picked: ""
            case .long: "按主题找资料，分章写成长报告"
            }
        }
    }

    enum Stage { case choosing, running, draft }

    let id = UUID()
    let kind: Kind
    var days = 7 { didSet { excluded = [] } }
    var months = 6 { didSet { excluded = [] } }
    /// The long report keeps what was unticked until it searches again.
    var topic = "" { didSet { if kind != .long { excluded = [] } } }
    var excluded = Set<String>()
    /// For the chosen articles: which ones, the answer that they come from, and the report that gets more of them.
    let picked: [String]
    let turn: ReviewTurn?
    let target: Article?

    var stage = Stage.choosing
    var step = 0
    /// The articles in the order of their numbers.
    var used = [(id: String, title: String)]()
    var title = ""
    var text = ""
    /// Empty when no model wrote it.
    var writer = ""
    var saving = false
    var error = ""

    // MARK: The long report

    var depth = LongReport.Depth.standard
    var focus = ""
    /// What the search found, the most relevant first. Empty when the articles were chosen by hand.
    var found = [TopicFinder.Hit]()
    var searched = ""
    /// How the last search went, and the focus that it wrote.
    var trail: TopicFinder.Trail?
    var autoFocus = ""
    var searching = false
    var remark = ""
    /// What goes with the running step, such as 12/27.
    var detail = ""
    @ObservationIgnored let cards = LongReport.Cards()

    init(_ kind: Kind, topic: String = "", picked: [String] = [], turn: ReviewTurn? = nil, target: Article? = nil) {
        (self.kind, self.picked, self.turn, self.target) = (kind, picked, turn, target)
        self.topic = topic
    }

    var heading: String { target.map { "追加到《\($0.title)》" } ?? (kind == .picked ? "所选资料的报告" : kind.rawValue) }
    /// A long report with a search or cards that were paid for stays on the desk until it is written.
    var isWorthKeeping: Bool { kind == .long && (wrote || searching || !found.isEmpty || !error.isEmpty) }
    /// Writing was started once, so there are cards that were paid for.
    var wrote = false
    /// What the report is about, as far as it was said.
    var subject: String { searched.isEmpty ? topic.trimmingCharacters(in: .whitespacesAndNewlines) : searched }
    var calls: Int { kind == .claims ? 2 : 1 }
    var steps: [String] {
        let first = "读取 \(used.count) 篇资料"
        return switch kind {
        case .topic: [first, "按时间排列", "写成报告"]
        case .long: [first, "逐篇做摘要卡", "归纳骨架", "分章撰写"]
        case .claims: [first, "摘出较早的判断", "对照之后的资料，写成报告"]
        default: [first, "写成报告"]
        }
    }

    /// The title when the model gives none, as Spark 1.0 writes it.
    var plainTitle: String {
        switch kind {
        case .reading, .clips: "\(kind.rawValue)：\(ReviewWriting.period(days, .now))"
        case .topic: "主题来龙去脉：\(topic)"
        case .claims: "观点检验：\(months) 个月前的判断"
        case .picked: ReviewWriting.pickedTitle(used.first?.title ?? "", count: used.count)
        case .long: "洞察报告：" + (subject.isEmpty ? ReviewWriting.pickedTitle(used.first?.title ?? "", count: used.count).replacing("综合小结：", with: "") : subject)
        }
    }

    /// The title with the one of the model, which the claims do not ask for.
    func title(_ named: String) -> String {
        if named.isEmpty || kind == .claims { return plainTitle }
        if kind == .long { return "洞察报告：" + String(named.prefix(50)) }
        return (kind == .picked ? "综合小结" : kind.rawValue) + "：" + named
    }
}

/// The articles that a report can use, and how many there were.
struct ReportMaterials {
    var items = [Article]()
    var all = 0
    /// For 「观点检验」: so many of the first ones are the earlier ones.
    var old = 0
}

extension Workspace {
    /// Opens the page on which a report is chosen for and written.
    func makeReport(_ draft: ReportDraft) {
        guard let jobs else { return }
        // A choice that was left without writing anything does not stay.
        jobs.review.reports.removeAll { $0.stage == .choosing && !$0.isWorthKeeping }
        jobs.review.reports.insert(draft, at: 0)
        show(.report(draft.id))
    }

    func reportMaterials(_ draft: ReportDraft, now: Date = .now) -> ReportMaterials {
        func day(_ article: Article) -> Date { article.modified ?? article.meta.collected ?? .distantPast }
        func newest(_ rows: [Article]) -> [Article] { rows.sorted { (day($0), $0.id) > (day($1), $1.id) } }
        let usable = articles.filter {
            !["报告", "简报"].contains($0.kind) && !isFolded($0) && ReviewPermission.forArticle($0, localLibrary: true) == .modelAllowed
        }
        func first(_ rows: [Article], _ most: Int) -> ReportMaterials { .init(items: Array(rows.prefix(most)), all: rows.count) }
        switch draft.kind {
        case .reading:
            let since = now.addingTimeInterval(-Double(draft.days) * 86_400)
            let dates = (journal?.lastReadingDates(for: recentlyRead) ?? [:]).filter { $0.value >= since && $0.value <= now }
            return first(usable.filter { dates[$0.id] != nil }.sorted { (dates[$0.id]!, $0.id) > (dates[$1.id]!, $1.id) }, ReviewWriting.mostRead)
        case .clips:
            let since = now.addingTimeInterval(-Double(draft.days) * 86_400)
            return first(newest(usable.filter { $0.kind == "剪藏" && (BriefScope.arrival($0) ?? .distantPast) >= since }), ReviewWriting.mostClips)
        case .topic:
            let rows = first(newest(usable.filter { $0.tags.contains(draft.topic) }), ReviewWriting.mostOnTopic)
            // As the question numbers them: the oldest first, those without a date last.
            return .init(items: rows.items.sorted {
                let one = $0.modified ?? $0.meta.collected ?? .distantFuture, other = $1.modified ?? $1.meta.collected ?? .distantFuture
                return Calendar.current.isDate(one, inSameDayAs: other) ? false : one < other
            }, all: rows.all)
        case .claims:
            let limit = now.addingTimeInterval(-Double(draft.months) * 30 * 86_400)
            let dated = newest(usable.filter { !$0.summary.isEmpty && ($0.modified ?? $0.meta.collected) != nil })
            let old = dated.filter { day($0) < limit }, new = dated.filter { day($0) >= limit }
            let used = Array(old.prefix(ReviewWriting.mostOld))
            return .init(items: used + new.prefix(ReviewWriting.mostNew), all: dated.count, old: used.count)
        case .picked:
            let chosen = (try? ReviewReport.materials(ids: draft.picked, in: articles, excluding: draft.target?.id)) ?? []
            return first(chosen, ReviewWriting.mostPicked)
        case .long:
            // By hand, or as the search ordered them. What may not go to a model is left out.
            let known = Dictionary(usable.map { ($0.id, $0) }) { first, _ in first }
            let ids = draft.picked.isEmpty ? draft.found.map(\.id) : draft.picked
            let rows = ids.compactMap { known[$0] }
            return .init(items: Array(rows.prefix(LongReport.mostMaterials)), all: draft.picked.isEmpty ? rows.count : draft.picked.count)
        }
    }

    /// What stands in the way of writing.
    func reportProblem(_ draft: ReportDraft, _ materials: ReportMaterials) -> String? {
        let old = materials.items.prefix(materials.old).filter { !draft.excluded.contains($0.id) }.count
        let count = materials.items.filter { !draft.excluded.contains($0.id) }.count
        if draft.kind == .topic && draft.topic.isEmpty { return "请选择主题。" }
        if draft.kind == .long {
            if jobs?.target(.summary).model.isEmpty != false || jobs?.target(.report).model.isEmpty != false { return "洞察长报告需要先设置日常摘要模型和报告模型。" }
            if draft.picked.isEmpty, draft.found.isEmpty { return draft.searched.isEmpty ? "先写主题，检索相关资料。" : "没有找到相关的资料。" }
            return count < 2 ? "请至少保留2篇资料。" : nil
        }
        if materials.items.isEmpty {
            return switch draft.kind {
            case .reading: "近 \(draft.days) 天没有阅读记录。"
            case .clips: "近 \(draft.days) 天没有剪藏。"
            case .claims: "没有带摘要的资料。"
            default: "没有可用的资料。"
            }
        }
        if draft.kind == .claims {
            if jobs?.target(.report).model.isEmpty != false { return "观点检验需要先设置报告模型。" }
            if old == 0 { return "没有更早的资料可以检验。" }
            if count == old { return "没有之后的资料可以对照。" }
        }
        return count == 0 ? "请至少保留一篇资料。" : nil
    }

    /// `share` shortens every article alike, so that all of them fit the model.
    private func source(_ article: Article, withText: Bool, share: Double = 1) -> ReviewWriting.Source {
        func room(_ most: Int) -> Int { max(80, Int(Double(most) * share)) }
        var source = ReviewWriting.Source(id: article.id, title: article.title, source: article.source)
        source.day = article.modified ?? article.meta.collected
        source.collected = article.meta.collected
        source.summary = String(article.summary.prefix(room(800)))
        let text = article.sections.filter { Article.localHeading($0) == nil }
        func start(_ most: Int) -> String {
            var body = ""
            for paragraph in text where body.count < most { body += (body.isEmpty ? "" : "\n") + paragraph.prefix(most - body.count) }
            return body
        }
        source.body = withText ? "" : start(room(1500))
        source.text = withText ? start(room(6000)) : ""
        let notes = extracts(article)
        let thoughts = notes.filter { $0.label == "读后感" }.map(\.text), marks = notes.filter { $0.label != "读后感" }
        source.notes = [thoughts.isEmpty ? "" : "我的读后感：" + thoughts.joined(separator: "\n"),
                        marks.isEmpty ? "" : "我的划线和批注：\n" + marks.map { "- " + $0.text + ($0.comment.isEmpty ? "" : "（批注：\($0.comment)）") }.joined(separator: "\n"),
                        article.remark.isEmpty ? "" : "备注：" + article.remark]
            .filter { !$0.isEmpty }.joined(separator: "\n").prefix(room(1200)).description
        source.isRead = (progress[article.id] ?? 0) >= 90
        source.tags = article.tags
        return source
    }

    private func reportApproval(_ draft: ReportDraft, _ ids: [String], _ question: String) -> ReviewScope.Confirmation? {
        guard let library = local, let jobs, (try? LibraryLocation(library.location.folder)) == library.location,
              let chosen = try? ReviewReport.materials(ids: ids, in: articles, excluding: draft.target?.id), chosen.map(\.id) == ids else { return nil }
        return .init(generation: library.generation, selection: Set(ids),
                     materials: chosen.map { .init($0, localLibrary: true, excerpts: extracts($0)) },
                     targets: .init(planner: nil, response: jobs.target(.report)), question: question, previous: nil, history: "", limit: 100)
    }

    /// Writes the report. Without a model it holds the excerpts of the articles, and `answerOnly` keeps the answer as it is.
    func writeReport(_ draft: ReportDraft, answerOnly: Bool = false) {
        if draft.kind == .long { return writeLongReport(draft) }
        guard let jobs, let library = local, !jobs.review.pending, !draft.saving else { return }
        let materials = reportMaterials(draft), again = draft.stage == .draft
        // Written once more, a report keeps its articles.
        let ids = again ? draft.used.map(\.id) : materials.items.map(\.id).filter { !draft.excluded.contains($0) }
        let known = Dictionary(articles.map { ($0.id, $0) }) { first, _ in first }
        let chosen = ids.compactMap { known[$0] }
        draft.error = ""
        guard !chosen.isEmpty, chosen.count == ids.count, again || reportProblem(draft, materials) == nil || answerOnly else {
            draft.error = "有资料已不在资料库，请重新选择。"
            return
        }
        let target = jobs.target(.report)
        let path = draft.target?.documents.first?.path ?? LibraryWriter.path(library, kind: "报告", title: "复盘")
        if target.model.isEmpty || answerOnly {
            let turn = draft.turn
            // The numbers of an answer belong to its own articles.
            let kept = turn.map { turn in turn.sources.compactMap { known[$0] } } ?? chosen
            draft.used = kept.map { ($0.id, $0.title) }
            draft.text = ReviewReport.draft(kept, workspace: self, turn: turn, path: path)
            // An answer that is kept as it is bears its question, as a saved discussion does.
            (draft.title, draft.writer, draft.stage) = (turn?.dialogue.question.map(ReviewWriting.discussionTitle) ?? draft.plainTitle, "", .draft)
            return
        }
        let route = ReviewScope.Targets(planner: nil, response: target)
        guard route.isConfigured else {
            draft.error = "请检查报告模型和服务地址。"
            return
        }
        let old = draft.kind != .claims ? [] : chosen.filter { article in (article.modified ?? article.meta.collected ?? .distantPast) < Date.now.addingTimeInterval(-Double(draft.months) * 30 * 86_400) }
        let new = draft.kind != .claims ? [] : chosen.filter { article in !old.contains { $0.id == article.id } }
        let order = draft.kind == .claims ? old + new : chosen, orderIDs = order.map(\.id)
        let used = Set(ids), now = Date.now
        func sources(_ share: Double) -> [ReviewWriting.Source] { order.map { source($0, withText: draft.kind == .picked, share: share) } }
        func question(_ sources: [ReviewWriting.Source]) -> String {
            switch draft.kind {
            case .reading: return ReviewWriting.reading(sources, days: draft.days, now: now)
            case .clips:
                return ReviewWriting.clips(sources, days: draft.days, now: now, earlier: articles.filter { $0.kind == "剪藏" && !used.contains($0.id) }.map(\.tags))
            case .topic: return ReviewWriting.topic(draft.topic, sources)
            case .claims: return ReviewWriting.claims(Array(sources.prefix(old.count)))
            case .long: return ""
            case .picked: return (draft.turn?.dialogue.question.map { "我想弄清楚的问题：\($0)\n\n" } ?? "") + ReviewWriting.picked(sources)
            }
        }
        /// The longer of the questions. Earlier claims are asked about twice, the second time with the newer articles.
        func length(_ sources: [ReviewWriting.Source], _ first: String) -> Int {
            draft.kind == .claims ? max(first.count, ReviewWriting.claims(Array(sources.dropFirst(old.count))).count + 4000) : first.count
        }
        // The model reads only so much: each article gets shorter until all of them fit.
        var share = 1.0, fitted = sources(share)
        var first = question(fitted)
        for _ in 0..<8 where length(fitted, first) > target.reportRoom {
            share *= Double(target.reportRoom) / Double(length(fitted, first)) * 0.9
            fitted = sources(share)
            first = question(fitted)
        }
        guard length(fitted, first) <= target.reportRoom else {
            draft.error = "资料太多，模型读不完。请去掉几篇，或缩短时间范围。"
            return
        }
        guard let approved = reportApproval(draft, orderIDs, first), !route.usesCloud || approved.canSend else {
            draft.error = "资料、权限或模型已变化，请重新选择。"
            return
        }
        let earlier = (used: draft.used, title: draft.title, text: draft.text, writer: draft.writer)
        draft.used = order.map { ($0.id, $0.title) }
        draft.stage = .running
        draft.step = 0
        let review = jobs.review
        review.start("生成报告") { [weak self] in
            @MainActor func ask(_ prompt: String) async throws -> String {
                let current: @MainActor () -> ReviewScope.Confirmation? = { self?.reportApproval(draft, orderIDs, first) }
                let request: @MainActor () async throws -> String = { try await target.research(prompt, "", most: 8000, report: true) }
                if route.usesCloud { return try await ReviewScope.send(approved, current: current, request: request) }
                try Task.checkCancellation()
                guard current() == approved else { throw LibraryIssue.changed }
                return try await request()
            }
            do {
                draft.step = 1
                var answer = "", claims = [Int]()
                if draft.kind == .claims {
                    guard let next = ReviewWriting.verdict(try await ask(first), old: Array(fitted.prefix(old.count)), new: Array(fitted.dropFirst(old.count))) else {
                        throw LibraryWriter.Failure("较早的资料里没有能检验的判断。")
                    }
                    claims = next.sources
                    draft.step = 2
                    answer = try await ask(next.prompt)
                } else {
                    if draft.kind == .topic { draft.step = 2 }
                    answer = try await ask(first)
                }
                try Task.checkCancellation()
                guard self?.local?.location == library.location else { throw LibraryIssue.changed }
                let (title, body) = ReviewWriting.split(answer)
                let text = ReviewWriting.cited(body, count: order.count, claims: claims, old: old.count).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { throw LibraryWriter.Failure("模型没有写出内容，请重试。") }
                draft.text = text
                draft.title = draft.title(title)
                draft.writer = target.model
                draft.stage = .draft
            } catch {
                // A report that was there before the attempt stays.
                (draft.used, draft.title, draft.text, draft.writer) = earlier
                draft.stage = again ? .draft : .choosing
                guard !Task.isCancelled else { return }
                draft.error = error is LibraryIssue ? "资料、权限或模型已变化，请重新生成。" :
                    (error as? LibraryWriter.Failure)?.errorDescription ?? "没有写成，请检查报告模型和服务连接。"
            }
        }
    }

    func drop(_ draft: ReportDraft) {
        if draft.searching { jobs?.review.stop() }
        jobs?.review.reports.removeAll { $0.id == draft.id }
    }

    /// The words of the file, with a link to every article.
    private func document(_ draft: ReportDraft, at path: String) -> String {
        guard !draft.writer.isEmpty else { return draft.text }
        let known = Dictionary(articles.map { ($0.id, $0) }) { first, _ in first }
        let sources = draft.used.enumerated().map { index, row in
            let link = known[row.id]?.documents.first.map { "　" + ReviewReport.link(to: $0.path, from: path) } ?? ""
            return "- [\(index + 1)] \(row.title)" + link
        }
        return draft.text + "\n\n## 出处\n\n" + sources.joined(separator: "\n")
    }

    func saveReport(_ draft: ReportDraft) {
        guard let jobs, let library = local, draft.stage == .draft, !draft.saving else { return }
        draft.error = ""
        if let old = draft.target {
            guard let target = articles.first(where: { $0.id == old.id }), let path = target.documents.first?.path else {
                draft.error = "原报告已不在资料库。"
                return
            }
            jobs.reportTarget = target
            jobs.report = document(draft, at: path)
            drop(draft)
            show(.page(.reports), fresh: true)
            tools("编辑")
            return
        }
        let type = draft.kind == .long ? "专题研究" : "阅读复盘"
        let destination = LibraryWriter.archiveDestination(library, kind: "报告", title: draft.title, source: "", reportType: type)
        let text = LibraryWriter.document(draft.title, kind: "报告", source: draft.kind == .picked ? "本机" : draft.kind.rawValue,
                                          body: document(draft, at: destination.path), published: Date.now.ISO8601Format())
        draft.saving = true
        Task {
            defer { draft.saving = false }
            do {
                guard (try? LibraryLocation(library.location.folder)) == library.location else { throw LibraryIssue.changed }
                let path = try destination.create("---\nstatus: 已完成\nreport_type: \(type)\n" + text.dropFirst(4))
                drop(draft)
                let isOpen = route.space == .review && route.articleID == nil && reviewPlace == .report(draft.id)
                if isOpen { show(.page(.reports), fresh: true) }
                if jobs.holdsLibrary { return rescanWhenIdle() }
                let refreshed = try await LocalLibrary.load(LocalLibrary.scan(library.location), replacing: library)
                reload(refreshed)
                if isOpen, route.space == .review, route.articleID == nil, let item = refreshed.articles.first(where: { $0.originals[path] != nil }) { open(item) }
            } catch { draft.error = error.localizedDescription }
        }
    }

    /// Opens the draft in the editor, to change it before it is saved.
    func editReport(_ draft: ReportDraft) {
        guard let jobs, let library = local, draft.stage == .draft, draft.target == nil else { return saveReport(draft) }
        jobs.reportTarget = nil
        jobs.report = document(draft, at: LibraryWriter.path(library, kind: "报告", title: draft.title))
        jobs.reportTitle = draft.title
        drop(draft)
        show(.page(.reports), fresh: true)
        tools("随手记")
    }
}
