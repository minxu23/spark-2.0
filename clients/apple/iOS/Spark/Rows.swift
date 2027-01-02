import SparkCore
import SparkMobile
import SwiftUI

/// Vertical rhythm is independent of the shelf's proportional horizontal margins.
enum ArticleListSpacing {
    static let top: CGFloat = 13
    static let bottom: CGFloat = 14
    static let metadata: CGFloat = 6
    static let summary: CGFloat = 3
}

/// An article in a list: its title, what it says, and at the end where it comes from and when.
struct ItemRow: View {
    /// `today` leaves out what the article says. `mixed` and `today` name the category, because all of them stand together.
    enum Style { case plain, today, shelf, mixed }

    let item: ShelfItem
    let style: Style
    let selected: Bool
    var order = ShelfOrder.newest
    /// Its day stands above it already.
    var isUnderDay = false
    /// The words of the search, and where they stand.
    var words: SearchWords?
    var hit: ShelfHit?
    /// What stands in place of the summary, such as how much was noted.
    var about: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(marked(item.title)).lettered(item.read == true ? .readTitle : .title).fontWeight(selected ? .bold : item.read == true ? .regular : .semibold)
                .foregroundStyle(Color.tone(item.read == true ? .muted : .ink))
            if let hit {
                Text(marked(hit.place.label, inside: false) + marked(hit.excerpt)).lettered(.summary).foregroundStyle(Color.tone(.ink)).lineLimit(3).padding(.top, ArticleListSpacing.summary)
            } else if let about {
                if !about.isEmpty { Text(simplified: about).lettered(.summary).foregroundStyle(Color.tone(.muted)).padding(.top, ArticleListSpacing.summary) }
            } else if style == .shelf || style == .mixed, let summary = item.summary, !summary.isEmpty {
                Text(simplified: summary).lettered(.summary).foregroundStyle(Color.tone(.muted)).lineLimit(2).padding(.top, ArticleListSpacing.summary)
            }
            RowFacts(origin, date, isAway: item.away == .own).padding(.top, ArticleListSpacing.metadata)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        // The weight of the title alone says nothing to a listener.
        .accessibilityValue([item.read.map { $0 ? "已读" : "未读" }, item.away == .own ? "还没下载到手机" : nil].compactMap { $0 }.joined(separator: "，"))
        .accessibilityAddTraits(.isButton)
    }

    private func marked(_ text: String, inside: Bool = true) -> AttributedString {
        var result = AttributedString(text)
        // The search covers the page, and there the setting for the whole app does not reach.
        result.languageIdentifier = "zh-Hans"
        for range in inside ? words?.ranges(in: text) ?? [] : [] {
            if let range = Range(range, in: result) { result[range].backgroundColor = Color.tone(.hit) }
        }
        return result
    }

    private var origin: String {
        if style == .plain { return item.kind == .job ? "节目" : "文章" }
        // The service does not say who shares it.
        let all = [style == .shelf && hit == nil ? nil : item.categoryTitle, item.away == .shared ? "别人分享" : nil, item.source, item.author].compactMap { $0 }
        var seen = Set<String>()
        return all.filter { !$0.isEmpty && seen.insert($0).inserted }.joined(separator: "，")
    }

    private var date: String {
        if order == .published, let published = item.published { return "发布于" + day(Date(timeIntervalSince1970: Double(published))) }
        return day(Date(timeIntervalSince1970: Double(item.updated)))
    }

    private func day(_ date: Date) -> String {
        let calendar = Calendar.current
        // A time that a source wrote may be of another zone, or none at all.
        if order != .published, isUnderDay, date >= calendar.startOfDay(for: calendar.date(byAdding: .day, value: -6, to: .now) ?? .now) { return date.clockWords }
        if order == .published, calendar.isDateInToday(date) { return "今天" }
        return date.listWords
    }
}

/// The last line of a row: where it comes from, and when.
struct RowFacts: View {
    let origin, date: String
    /// Its text is still on the service.
    let isAway: Bool
    @Environment(\.dynamicTypeSize) private var textSize

    init(_ origin: String, _ date: String = "", isAway: Bool = false) { (self.origin, self.date, self.isAway) = (origin, date, isAway) }

    var body: some View {
        // Large words need the whole width.
        let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 7))
        layout {
            if !origin.isEmpty { Text(simplified: origin).lineLimit(textSize.isAccessibilitySize ? 2 : 1) }
            if !textSize.isAccessibilitySize { Spacer(minLength: 0) }
            HStack(spacing: 5) {
                if isAway { Image(systemName: "cloud").imageScale(.small).accessibilityHidden(true) }
                if !date.isEmpty { Text(date).monospacedDigit().lineLimit(1) }
            }
            .layoutPriority(1)
        }
        .lettered(.meta).foregroundStyle(Color.tone(.muted)).tightDigits()
    }
}

/// A title with one line below it, in the lists of anything else than articles.
struct PlainRow: View {
    let title, detail: String
    /// Something that needs attention is brown.
    let tone: Tone
    let isBold: Bool

    init(_ title: String, _ detail: String = "", tone: Tone = .muted, isBold: Bool = false) { (self.title, self.detail, self.tone, self.isBold) = (title, detail, tone, isBold) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(simplified: title).lettered(.title).fontWeight(isBold ? .bold : .semibold).foregroundStyle(Color.tone(.ink))
            // A reason may be long, so it is never cut.
            if !detail.isEmpty { Text(simplified: detail).lettered(.meta).foregroundStyle(Color.tone(tone)).tightDigits().padding(.top, 6) }
        }
        .multilineTextAlignment(.leading).frame(maxWidth: .infinity, minHeight: 30, alignment: .leading).contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

extension ShelfHit.Place {
    /// What the words belong to, when that is not the text.
    var label: String {
        switch self {
        case .body: ""
        case .note: "笔记："
        case .quote: "划线："
        case .reflection: "读后感："
        case .transcript: "文字记录："
        case .tag: "标签："
        }
    }
}

extension ShelfOrder {
    var title: String {
        switch self {
        case .newest: "最近更新"
        case .oldest: "最早更新"
        case .published: "发表时间"
        case .name: "名称"
        case .unread: "未读优先"
        }
    }
}

/// How each part of the shelf is sorted. Every one keeps its own way, as in Spark 1.0.
struct ShelfOrders: RawRepresentable {
    private var all: [String: String]

    init() { all = [:] }
    init?(rawValue: String) { all = (try? JSONDecoder().decode([String: String].self, from: Data(rawValue.utf8))) ?? [:] }
    var rawValue: String { (try? JSONEncoder().encode(all)).map { String(decoding: $0, as: UTF8.self) } ?? "" }

    subscript(_ part: ShelfFilter) -> ShelfOrder {
        // All sources are sorted alike, so their names are not kept here.
        get { all[Self.name(part)].flatMap(ShelfOrder.init) ?? .newest }
        set { all[Self.name(part)] = newValue.rawValue }
    }

    private static func name(_ part: ShelfFilter) -> String { part.source.isEmpty ? part.list.rawValue + "/" + part.category : "source" }
}

extension ShelfItem {
    var categoryTitle: String { category.flatMap { $0.isEmpty ? nil : $0 } ?? "未分类" }
}


extension Date {
    /// 「12 月 25 日」, whatever region the phone is set to.
    var dayWords: String { let parts = Calendar.current.dateComponents([.month, .day], from: self); return "\(parts.month!)月\(parts.day!)日" }
    /// The time of today, else 「昨天」 or the day.
    var listWords: String {
        let calendar = Calendar.current
        if calendar.isDateInToday(self) { return clockWords }
        if calendar.isDateInYesterday(self) { return "昨天" }
        return calendar.isDate(self, equalTo: .now, toGranularity: .year) ? dayWords : yearWords + dayWords
    }
    /// 「16:05」, on the 24-hour clock whatever the phone is set to.
    var clockWords: String {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: self)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }
    /// 「1月8日」, with its year when that is another one.
    var dateWords: String { Calendar.current.isDate(self, equalTo: .now, toGranularity: .year) ? dayWords : yearWords + dayWords }
    /// A day and a time of it. Today needs only the time.
    var momentWords: String { Calendar.current.isDateInToday(self) ? clockWords : listWords + " " + clockWords }
    fileprivate var yearWords: String { "\(Calendar.current.component(.year, from: self))年" }
}

extension Int {
    /// 「1,087」 also where a region would write a point, which looks like a fraction beside Chinese words.
    var words: String { formatted(.number.locale(Locale(identifier: "zh-Hans"))) }
}

extension View {
    /// A row of a card that holds several, such as the categories of 「书架」: `inner` from the edges of the card to the words.
    func cardRow(isFirst: Bool = false, isLast: Bool = false, selected: Bool = false, radius: CGFloat = 16, inner: CGFloat = 14) -> some View {
        listRowInsets(EdgeInsets(top: 0, leading: BlueTopMeasure.margin + inner, bottom: 0, trailing: BlueTopMeasure.margin + inner))
            .listRowSeparator(.hidden)
            .listRowBackground(CardRowGround(isFirst: isFirst, isLast: isLast, selected: selected, radius: radius, inner: inner))
    }
}

private struct CardRowGround: View {
    let isFirst, isLast, selected: Bool
    let radius, inner: CGFloat

    var body: some View {
        let top = isFirst ? radius : 0, bottom = isLast ? radius : 0
        PageRowGround().overlay {
            UnevenRoundedRectangle(topLeadingRadius: top, bottomLeadingRadius: bottom, bottomTrailingRadius: bottom, topTrailingRadius: top, style: .continuous)
                .fill(Color.tone(.soft))
                .overlay { if selected { Color.chosen.overlay(alignment: .leading) { Color.tone(.signal).frame(width: 3).padding(.vertical, 12) } } }
                .overlay(alignment: .bottom) { if !isLast { Color.tone(.rule).frame(height: 1).padding(.horizontal, inner) } }
                .padding(.horizontal, BlueTopMeasure.margin)
        }
    }
}
