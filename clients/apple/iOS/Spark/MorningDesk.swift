import SparkCore
import SparkMobile
import SwiftUI

enum MorningRoute: Hashable {
    case change, discovery, question, checks, following, settings, intake, receipt, materials, passage
    var title: String {
        switch self {
        case .passage: "原段与出处"
        case .change: "变化详情"
        case .discovery: "新线索"
        case .question: "待查证"
        case .checks: "检查记录"
        case .following: "我的关注"
        case .settings: "跟踪设置"
        case .intake: "收录资料"
        case .receipt: "归并记录"
        case .materials: "研究资料"
        }
    }
}

/// Per window. Keep decision records only while active. Read passages
/// from the same permission-filtered catalog as the V60 research desk.
@MainActor @Observable final class MorningDesk {
    private static let windows = NSMapTable<SparkChrome, MorningDesk>(
        keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)

    static func inWindow(_ chrome: SparkChrome) -> MorningDesk {
        if let value = windows.object(forKey: chrome) { return value }
        let value = MorningDesk()
        windows.setObject(value, forKey: chrome)
        return value
    }

    var path = [MorningRoute]()
    var passage: MorningCitation?
    var selected: UUID?
    var store: MorningStore?
    var preferences: MorningPreferences {
        get { store?.value ?? MorningPreferences() }
        set {
            guard let store else { return }
            let previous = store.value
            store.value = newValue
            if previous.reminderTime != store.value.reminderTime || previous.reminder != store.value.reminder {
                MorningReminders.shared.update(store)
            }
        }
    }
    var decisions = [UUID: [StudyDecision]]()
    var plan: String {
        preferences.frequency == "手动" ? "手动" : preferences.frequency + " " + preferences.time.clockWords
    }
    var reminderDescription: String {
        var settings = preferences
        settings.reminder = true
        if settings.frequency == "手动" { return "手动检查期间不发送提醒。" }
        guard settings.reminderTime != nil else { return "检查时刻在免打扰时段内，不发送提醒。" }
        return (settings.frequency == "每周" ? "每周一 " : "每日 ") + settings.time.clockWords + " 提醒。"
    }
    func preferred(_ item: ShelfItem) -> Bool {
        let text = [item.title, item.source ?? "", item.summary ?? ""].joined(separator: " ")
        return preferences.subjects.contains { !preferences.disabled.contains($0) && text.localizedCaseInsensitiveContains($0) }
    }
    var problem: String?
    var blocked = Set<UUID>()
    // The catalog clears its contents while inactive. Retain only IDs for revalidation.
    var priorInputs = [UUID: [String]]()
    var source: MorningSource?

    func reset() {
        path = []; selected = nil; passage = nil; decisions = [:]; store = nil; problem = nil
        blocked = []; priorInputs = [:]; source = nil
    }

    func report(_ catalog: StudyCatalog) -> ResearchArchive? {
        if let selected { return catalog.reports.first { $0.id == selected } }
        return catalog.featured
    }

    func open(_ route: MorningRoute, for report: ResearchArchive?) {
        if path.isEmpty { selected = report?.id }
        problem = nil
        if route == .change, let report { preferences.seen.insert(report.id) }
        path.append(route)
    }

    func checks(_ subscriptions: Subscriptions?) -> [MorningCheck] {
        (subscriptions?.feeds ?? []).map {
            MorningCheck(id: $0.id, title: $0.title, checked: $0.checked, failed: $0.failure != nil)
        }
    }

    /// A scheduled review can exist before the reader opts into following the question.
    func follows(_ report: ResearchArchive) -> Bool {
        guard let key = report.morningQuestionKey else { return false }
        return preferences.trackedQuestions.contains(key)
    }

    func toggleQuestion(_ report: ResearchArchive) {
        guard let key = report.morningQuestionKey else { return }
        if follows(report) { preferences.trackedQuestions.remove(key) }
        else { preferences.trackedQuestions.insert(key) }
    }

    func deadline(_ report: ResearchArchive) -> Date? {
        guard let key = report.morningQuestionKey else { return nil }
        return preferences.dates[key]
    }

    func schedule(_ report: ResearchArchive, for date: Date?) {
        guard let key = report.morningQuestionKey else { return }
        preferences.dates[key] = date
    }

    /// Reject the whole judgment immediately, then check each cached source by ID.
    /// A second, independently readable document may have the very same title.
    func reject(_ report: ResearchArchive, connection: Connection, episodes: Episodes) async {
        await reject(report.id, ids: report.inputs?.ids ?? [], connection: connection, episodes: episodes)
    }

    func reject(_ archive: UUID, ids: [String], connection: Connection, episodes: Episodes) async {
        blocked.insert(archive)
        if passage?.archive == archive { passage = nil }
        decisions[archive] = nil
        await MorningAccess.forConnection(connection).check(archive, ids: ids, episodes: episodes)
    }

    func verify(_ report: ResearchArchive, connection: Connection, session: MobileSession) async -> Bool {
        guard let episodes = session.episodes, session.current === connection, connection.isLocal else { return false }
        let requested = MorningSource(connection)
        let account = session.connection?.id
        let allowed = await episodes.readableReport(report)
        guard !Task.isCancelled, session.episodes === episodes, session.current === connection, session.connection?.id == account,
              requested == MorningSource(connection), source == requested else { return false }
        guard allowed else {
            await reject(report, connection: connection, episodes: episodes)
            return false
        }
        return !blocked.contains(report.id)
    }

    /// Opening the reader is a fresh authorization boundary. A matching title
    /// or a repeated string alone isn't enough to pick a paragraph.
    func locate(_ index: Int, report: ResearchArchive, connection: Connection,
                session: MobileSession, place: Place, full: Bool = false, notes: Bool = false) async {
        guard let episodes = session.episodes, connection.isLocal, session.current === connection,
              !blocked.contains(report.id), let ids = report.inputs?.ids, ids.indices.contains(index),
              let excerpts = report.excerpts, excerpts.indices.contains(index) else { return }
        let requested = MorningSource(connection)
        let originalPath = path
        let id = ids[index], excerpt = excerpts[index]
        let account = session.connection?.id
        guard await verify(report, connection: connection, session: session) else { return }
        guard !Task.isCancelled, session.current === connection, source == requested, path == originalPath else { return }
        let document = try? await connection.client.reader(kind: .doc, id: id)
        let readable = await episodes.readableReport(report)
        guard !Task.isCancelled, requested == MorningSource(connection), session.current === connection,
              session.episodes === episodes, session.connection?.id == account, source == requested, path == originalPath, place.tab == .today else { return }
        guard readable, let document, document.id == id, document.rev == excerpt.revision,
              document.title == excerpt.title, !blocked.contains(report.id) else {
            await reject(report, connection: connection, episodes: episodes)
            return
        }
        let blocks = SparkText.paragraphs(document.body)
        guard let quote = report.morningQuote(index) else {
            problem = "引文已变化，请重新查证。"
            return
        }
        let needle = SparkText.nfc(quote.trimmingCharacters(in: .whitespacesAndNewlines))
        let matches = blocks.indices.filter { SparkText.nfc(blocks[$0]).contains(needle) }
        guard !needle.isEmpty, matches.count == 1, let n = matches.first else {
            problem = "无法唯一定位原段，请在研究材料中核对摘录。"
            return
        }
        let paragraph = SparkText.nfc(blocks[n])
        guard let match = paragraph.range(of: needle, options: .literal),
              paragraph[match.upperBound...].range(of: needle, options: .literal) == nil else {
            problem = "同一段内有多处匹配，请在研究材料中核对摘录。"
            return
        }
        let target = ReviewSource(kind: .doc, id: id, rev: document.rev, section: .body, paragraph: n, quote: blocks[n])
        problem = nil
        if full {
            guard passage?.archive == report.id, passage?.target == target else {
                problem = "原段已变化，请重新选择。"
                return
            }
            let page = connection.page(kind: .doc, id: id, title: excerpt.title, updated: document.updated)
            page.jump(to: target)
            if notes { page.aside = .notes }
            place.today = .init(kind: .doc, id: id)
        } else {
            let previous = blocks[..<n].suffix(3).filter { $0 != "# " + excerpt.title }
            passage = MorningCitation(archive: report.id, index: index, target: target,
                                      updated: document.updated, title: document.title, quote: needle,
                                      previous: Array(previous), next: Array(blocks.dropFirst(n + 1).prefix(3)))
            if path.last != .passage { open(.passage, for: report) }
        }
    }
}

struct MorningCitation {
    let archive: UUID
    let index: Int
    let target: ReviewSource
    let updated: Int
    let title, quote: String
    let previous, next: [String]
}

struct MorningCheck: Identifiable {
    let id: UUID
    let title: String
    let checked: Date?
    let failed: Bool
    var complete: Bool { !failed && checked.map { Calendar.current.isDateInToday($0) } == true }
}

extension ResearchArchive {
    var morningTitle: String {
        let header = markdown.split(separator: "\n").first.map(String.init) ?? ""
        return header.hasPrefix("# ") ? String(header.dropFirst(2)) : studyTitle
    }

    func morningQuote(_ index: Int) -> String? {
        guard let excerpts, excerpts.indices.contains(index) else { return nil }
        let text = excerpts[index].paragraphs
        guard let anchor = evidence?.anchors.first(where: { $0.source == index + 1 }) else { return text.first }
        guard anchor.matches(text) else { return nil }
        return String(text[anchor.paragraph - 1].dropFirst(anchor.offset).prefix(anchor.length))
    }

    var morningSummary: String {
        let summary = ResearchDialogue.Page.summary.text(in: markdown)
        return summary.isEmpty ? studyLead : readingLine(summary).prose
    }

    var leadSource: Int? {
        let claim = studyPending.first ?? claims.first
        guard let anchor = evidence?.anchors.first(where: { $0.claim == claim?.id }),
              excerpts?.indices.contains(anchor.source - 1) == true else { return nil }
        return anchor.source - 1
    }

    var openQuestion: String? {
        versions?.current?.pending.first ?? reviews.last(where: { $0.dismissed != true && $0.branch != nil })?.branch?.question
    }

    var morningQuestionKey: String? {
        openQuestion.map { ResearchArchive.fingerprint(id.uuidString, [$0]) }
    }

    /// Reviews can use a stable source ID or a fingerprint of the reviewed selection.
    /// Never take an unrelated branch just because it was recorded most recently.
    var morningDiscovery: Branch? {
        guard let index = backgroundSource, let ids = inputs?.ids, ids.indices.contains(index),
              let excerpt = excerpts?[index] else { return nil }
        let key = ResearchArchive.fingerprint(ids[index], excerpt.paragraphs)
        return reviews.reversed().compactMap { review -> Branch? in
            guard review.dismissed != true, review.source == ids[index] || review.source == key,
                  let branch = review.branch, !branch.quote.isEmpty,
                  excerpt.paragraphs.contains(where: { $0.contains(branch.quote) }) else { return nil }
            return branch
        }.first
    }

    var discoveryTitle: String {
        if let branch = morningDiscovery, let index = backgroundSource,
           branch.question != excerpts?[index].title { return branch.question }
        return "这份材料能回答研究问题吗？"
    }

    // Only explicit observation identifiers can merge different documents.
    var groupedSources: [Set<Int>] {
        let links = evidence?.anchors.filter { $0.observation != nil } ?? []
        return Dictionary(grouping: links, by: \.observation).values
            .map { Set($0.map { $0.source - 1 }) }.filter { $0.count > 1 }
            .sorted { ($0.min() ?? 0) < ($1.min() ?? 0) }
    }

    var backgroundSource: Int? {
        let cited = Set(evidence?.anchors.map { $0.source - 1 } ?? [])
        guard let ids = inputs?.ids else { return nil }
        return excerpts?.indices.first { ids.indices.contains($0) && !cited.contains($0) }
    }
}

struct MorningBulletin {
    var state: String
    var title: String
    var detail: String
    var action: String
    var route: MorningRoute = .checks
    var history = false
    var deferred = false
    var showWatch = false

    @MainActor static func make(report: ResearchArchive?, desk: MorningDesk, feeds: Subscriptions?) -> Self? {
        if !desk.blocked.isEmpty {
            return Self(state: "访问已变更", title: "引用资料已变化或不可用",
                        detail: "已隐藏相关原文和摘要。核对权限和版本前，无法确认依赖这些资料的修订。", action: "查看检查记录")
        }
        let checks = desk.checks(feeds)
        let missing = checks.filter { !$0.complete }
        if let failed = missing.first(where: \.failed), report?.studyPending.isEmpty != false {
            let last = failed.checked.map { "，上次成功检查于" + $0.dayWords + " " + $0.clockWords } ?? ""
            return Self(state: "检查未完成", title: "还有\(missing.count) 个来源未能检查",
                        detail: "已核对 \(checks.count - missing.count) 个来源。\(failed.title) 暂时无法检查\(last)。",
                        action: "补查来源")
        }
        if let report {
            let id = report.id
            if let date = desk.deadline(report), date <= .now {
                return Self(state: "到期未决", title: "已到约定的复核日", detail: report.openQuestion ?? report.studyLead,
                            action: "查看待核项", route: .question)
            }
            let decisions = desk.decisions[id] ?? []
            let claims = report.studyPending
            let active = claims.filter { claim in
                !decisions.contains { $0.claim == claim.id }
            }
            let latest = claims.compactMap { claim in decisions.last { $0.claim == claim.id } }
            if let due = latest.first(where: { ($0.due ?? .distantFuture) <= .now }) {
                let claim = claims.first { $0.id == due.claim }
                return Self(state: "到期未决", title: "今天到了约定的复核日",
                            detail: claim.map { report.studyText($0) } ?? report.studyLead,
                            action: "查看待核项", route: .change)
            }
            if !active.isEmpty {
                let count = active.count
                let state = desk.preferences.seen.contains(id) ? "已阅 · 待复核" : (count == 1 ? "一项判断待复核" : "\(count) 项判断待复核")
                return Self(state: state, title: report.morningTitle, detail: report.morningSummary,
                            action: "查看变化", route: .change, showWatch: true)
            }
            if let later = latest.first(where: { $0.due != nil || $0.action == .evidence }) {
                let text = later.due.map { $0.dayWords + "复核" } ??
                    (desk.preferences.paused.contains(id) ? "等待新证据 · 跟踪已暂停" : "等待新证据")
                return Self(state: "已暂缓", title: report.studyTitle, detail: text, action: "现在复核",
                            route: .change, deferred: true, showWatch: true)
            }
            if let reviewed = latest.max(by: { $0.date < $1.date }), Calendar.current.isDateInToday(reviewed.date) {
                let revisions = decisions.filter { $0.claim == reviewed.claim && $0.action == .revise }
                return Self(state: "已复核 · 第 \(revisions.count + 1) 版", title: report.morningTitle,
                            detail: revisions.last?.text ?? report.studyLead, action: "查看复核结果",
                            route: .change, history: true, showWatch: true)
            }
            if let group = report.groupedSources.first, Calendar.current.isDateInToday(report.created) {
                return Self(state: "已归并", title: "同一观测只计一次",
                            detail: "有 \(group.count) 份资料引用了同一观测。各篇原文仍可分开阅读。", action: "查看归并记录", route: .receipt)
            }
        }
        if let last = checks.compactMap(\.checked).max(), missing.isEmpty,
           report?.openQuestion == nil, feeds?.progress == nil, feeds?.problem == nil,
           feeds?.feeds.contains(where: { $0.arrived.map { Calendar.current.isDateInToday($0) } == true }) != true {
            return Self(state: "已检查", title: "关注的来源暂无更新",
                        detail: "\(last.clockWords) 已查完 \(checks.count) 个来源，今天没有新收录。", action: "查看检查记录")
        }
        return nil
    }
}

/// Shared by the list, recent arrivals and focus queue for this connection only.
@MainActor @Observable final class MorningAccess {
    private static let connections = NSMapTable<Connection, MorningAccess>(
        keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)

    static func forConnection(_ connection: Connection) -> MorningAccess {
        if let existing = connections.object(forKey: connection) { return existing }
        let access = MorningAccess()
        connections.setObject(access, forKey: connection)
        return access
    }

    private var withheld = [UUID: Set<String>]()
    private var requests = [UUID: UUID]()
    var excluded: Set<ShelfItem.Key> {
        Set(withheld.values.joined().map { ShelfItem.Key(kind: .doc, id: $0) })
    }

    func allow(_ id: UUID) {
        guard withheld[id] != nil else { return }
        requests[id] = nil
        withheld[id] = nil
    }

    func check(_ archive: UUID, ids: [String], episodes: Episodes) async {
        let token = UUID()
        requests[archive] = token
        withheld[archive] = Set(ids)
        guard let sources = try? await episodes.studySources(), requests[archive] == token else { return }
        withheld[archive] = Set(ids).subtracting(sources.map(\.id))
        requests[archive] = nil
    }
}
