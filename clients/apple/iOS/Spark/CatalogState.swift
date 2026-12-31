import SparkCore
import SparkMobile
import SwiftUI

@MainActor @Observable final class CatalogState {
    struct Options: Equatable {
        var groups = true
        var query = ""
        var year: Int?
        var month: Int?
        var opened = false
        var topic: String?
        var scope = CatalogScope.all
        var pdf = CatalogPDFScope.all

        func includes(_ item: ShelfItem, in category: String) -> Bool {
            if opened, item.read != true { return false }
            guard category != "会议", year != nil || month != nil else { return true }
            let date = Date(timeIntervalSince1970: Double(item.published ?? item.updated))
            let parts = Calendar.current.dateComponents([.year, .month], from: date)
            return (year == nil || parts.year == year) && (month == nil || parts.month == month)
        }
    }

    private var categories = [String: Options]()
    private let meetings = CatalogLocalIndex()
    private let podcasts = CatalogLocalIndex()

    func directory(_ connection: Connection, _ kind: CatalogKind) -> CatalogDirectory {
        CatalogDirectory(connection: connection, kind: kind, local: kind == .meeting ? meetings : podcasts)
    }

    @ObservationIgnored private var scope: String?

    func switchCatalog(to key: String) {
        guard scope != key else { return }
        scope = key
        meetings.clear()
        podcasts.clear()
        categories.removeAll()
        pins = UserDefaults.standard.data(forKey: key)
            .flatMap { try? JSONDecoder().decode(Set<CatalogSource>.self, from: $0) } ?? []
        tallies.removeAll()
        documentTallies.removeAll()
        attachmentTallies.removeAll()
        source = nil
        original = nil
    }

    /// A new source never inherits an article selection from the previous one.
    func show(_ destination: CatalogSource, in place: Place) {
        place.shelf = nil
        place.visit = nil
        original = nil
        source = destination
    }

    var source: CatalogSource?
    var original: ShelfItem.Key?
    var tallies = [CatalogKind: String]()
    var documentTallies = [ShelfFilter: String]()
    var attachmentTallies = [CatalogPDFScope: String]()
    private(set) var pins = Set<CatalogSource>()

    func options(_ category: String) -> Options { categories[category] ?? Options() }

    func update(_ category: String, _ change: (inout Options) -> Void) {
        var options = options(category)
        change(&options)
        categories[category] = options
    }

    func update(_ category: String, query: String) { update(category) { $0.query = query } }

    /// Bind an old display-name pin only when both the directory and the active
    /// subscription list agree. Never transfer a pin from one feed ID to another.
    func resolveLegacyPins(_ snapshot: CatalogSnapshot, metadata: CatalogFeedMetadata, kind: CatalogKind) {
        guard !pins.isEmpty else { return }
        var updated = pins
        for pin in pins where pin.kind == kind && pin.feedID == nil {
            guard let feed = metadata.feed(pin) else { continue }
            let matches = snapshot.groups.filter { $0.source.name == pin.name && $0.source.year == pin.year }
            guard matches.count == 1, let source = matches.first?.source, source.feedID == feed.id else { continue }
            updated.remove(pin)
            updated.insert(source)
        }
        guard updated != pins else { return }
        pins = updated
        if let scope, let data = try? JSONEncoder().encode(pins) { UserDefaults.standard.set(data, forKey: scope) }
    }

    func togglePin(_ source: CatalogSource) {
        pins.formSymmetricDifference([source])
        if let scope, let data = try? JSONEncoder().encode(pins) { UserDefaults.standard.set(data, forKey: scope) }
    }

    func clear(_ category: String) {
        update(category) { $0 = Options(groups: $0.groups, query: $0.query) }
    }
}

enum CatalogScope: String, CaseIterable {
    case all, subscribed, unsubscribed, pinned, singles, playlist

    var byEpisode: Bool { self == .singles || self == .playlist }

    func title(_ locale: Locale) -> String {
        switch self {
        case .all: catalogWords(locale, "全部收录", "All saved")
        case .subscribed: catalogWords(locale, "已订阅", "Subscribed")
        case .unsubscribed: catalogWords(locale, "未订阅", "Unsubscribed")
        case .pinned: catalogWords(locale, "已固定", "Pinned")
        case .singles: catalogWords(locale, "单集收录", "Saved episodes")
        case .playlist: catalogWords(locale, "零星学习", "Learning playlist")
        }
    }
}

enum CatalogPDFScope: String, CaseIterable {
    case all, withPDF, text

    func title(_ locale: Locale) -> String {
        switch self {
        case .all: catalogWords(locale, "全部论文", "All papers")
        case .withPDF: catalogWords(locale, "有 PDF", "With PDF")
        case .text: catalogWords(locale, "仅文字", "Text only")
        }
    }
}

enum CatalogKind: String, Hashable, Codable {
    case podcast = "播客", meeting = "会议", information = "信息"

    func mode(_ locale: Locale, groups: Bool) -> String {
        switch (self, groups) {
        case (.podcast, true): catalogWords(locale, "按节目", "By show")
        case (.podcast, false): catalogWords(locale, "按单集", "By episode")
        case (.meeting, true): catalogWords(locale, "按会议", "By conference")
        case (.meeting, false): catalogWords(locale, "按资料", "By material")
        case (.information, true): catalogWords(locale, "按订阅源", "By source")
        case (.information, false): catalogWords(locale, "按文章", "By article")
        }
    }

    func prompt(_ locale: Locale, groups: Bool) -> String {
        switch (self, groups) {
        case (.podcast, true): catalogWords(locale, "搜索节目或单集", "Search shows or episodes")
        case (.podcast, false): catalogWords(locale, "搜索单集标题、正文或节目", "Search title, text, or show")
        case (.meeting, true): catalogWords(locale, "搜索会议、年份或演讲", "Search conferences, years, or talks")
        case (.meeting, false): catalogWords(locale, "搜索会议资料", "Search conference materials")
        case (.information, true): catalogWords(locale, "搜索订阅源名称", "Search source names")
        case (.information, false): catalogWords(locale, "搜索文章标题、正文或来源", "Search title, text, or source")
        }
    }

    func count(_ count: Int, locale: Locale, groups: Bool, more: Bool = false) -> String {
        let n = count.formatted() + (more ? "+" : "")
        switch (self, groups) {
        case (.podcast, true): return catalogWords(locale, "\(n) 档节目", "\(n) shows")
        case (.podcast, false): return catalogWords(locale, "\(n) 期", "\(n) episodes")
        case (.meeting, true): return catalogWords(locale, "\(n) 场会议", "\(n) conferences")
        case (.information, true): return catalogWords(locale, "\(n) 个订阅源", "\(n) sources")
        default: return catalogWords(locale, "\(n) 篇", "\(n) articles")
        }
    }
}

struct CatalogSource: Hashable, Identifiable, Codable {
    let kind: CatalogKind
    let name: String
    let year: String
    var feedID: UUID? = nil

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.kind == rhs.kind && lhs.year == rhs.year && lhs.feedID == rhs.feedID
            && (lhs.feedID != nil || lhs.name == rhs.name)
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(kind)
        hasher.combine(year)
        hasher.combine(feedID)
        if feedID == nil { hasher.combine(name) }
    }

    var id: Self { self }
    var title: String { year.isEmpty ? name : "\(name) \(year)" }
}

func catalogWords(_ locale: Locale, _ zh: String, _ en: String) -> String {
    locale.language.languageCode == .english ? en : zh
}

extension ShelfFilter {
    func catalogTitle(_ locale: Locale) -> String {
        let translated: String
        switch title {
        case "全部资料": translated = "All materials"
        case "星标": translated = "Starred"
        case "稍后再读": translated = "Read later"
        case "读书笔记", "我的笔记": translated = "Reading notes"
        case "未读": translated = "Unread"
        case "最近打开": translated = "Recently read"
        case "云端": translated = "Cloud"
        case "与我分享": translated = "Shared with me"
        case "未分类": translated = "Uncategorized"
        case "剪藏": translated = "Clips"
        case "随手记": translated = "Jottings"
        case "论文": translated = "Papers"
        case "播客": translated = "Podcasts"
        case "会议": translated = "Conferences"
        case "信息": translated = "News"
        case "简报": translated = "Briefs"
        case "报告": translated = "Reports"
        default: return title
        }
        return catalogWords(locale, title, translated)
    }
}

func catalogProblem(_ error: Error, locale: Locale = .current) -> String {
    let problem = error as? ReadingProblem
    if problem?.hidesContent == true {
        return catalogWords(locale, "资料已不可用或权限已变更。", "The material is unavailable or access has changed.")
    }
    return catalogWords(locale, "资料暂时读不到，请重试。", "The material could not be loaded. Try again.")
}
