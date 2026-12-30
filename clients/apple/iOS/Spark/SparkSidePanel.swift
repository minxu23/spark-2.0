import SwiftUI
import SparkCore
import SparkMobile

struct SparkSidePanel: View {
    let connection: Connection
    @Environment(Place.self) private var place
    @Environment(SparkChrome.self) private var chrome
    @Environment(\.sparkForm) private var form
    @StudyLanguage private var t

    private var pendingSources: SubscriptionPendingSources? {
        guard form == .pad, place.tab == .mine else { return nil }
        return chrome.pendingSources
    }

    private var context: String? {
        switch place.tab {
        case .today: "关注"
        case .review: "研究"
        case .mine: pendingSources == nil ? nil : t("待选来源", "Pending sources")
        case .shelf:
            switch place.base?.category {
            case "播客", "信息": "分类"
            case "会议": "年份"
            default: nil
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let context {
                HStack {
                    option(context, shelf: false)
                    Spacer()
                    option("书架", shelf: true)
                }
                .overlay(alignment: .bottom) { Rule() }
                .padding(.bottom, 10)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if context == nil || chrome.shelfPanel {
                        ShelfLinks(connection: connection)
                    } else {
                        switch place.tab {
                        case .today: FollowingPanel(connection: connection)
                        case .review: StudyPanel(connection: connection)
                        case .shelf: CatalogPanel(connection: connection)
                        case .mine:
                            if let pendingSources { PendingSourcesPanel(sources: pendingSources) }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 30)
            }
            .scrollIndicators(.hidden)
        }
        .padding(.leading, form == .pad ? 29 : 20)
        .padding(.trailing, form == .pad ? 44 : 20)
        .padding(.top, 10)
        .onChange(of: place.base) { chrome.shelfPanel = false }
    }

    private func option(_ title: String, shelf: Bool) -> some View {
        let active = chrome.shelfPanel == shelf
        return Button { chrome.shelfPanel = shelf } label: {
            Text(title).font(.subheadline.weight(.medium))
                .foregroundStyle(Color.tone(active ? .accent : .muted))
                .frame(minHeight: 46)
                .overlay(alignment: .bottom) {
                    if active { Color.tone(.signal).frame(height: 2) }
                }
                .frame(minWidth: 44, alignment: shelf ? .trailing : .leading)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

private struct PendingSourcesPanel: View {
    let sources: SubscriptionPendingSources
    @StudyLanguage private var t

    var body: some View {
        let choices = sources.choices
        LazyVStack(alignment: .leading, spacing: 0) {
            row(t("全部待选", "All pending"), count: choices.reduce(0) { $0 + $1.count }, id: nil)
            ForEach(choices) { choice in
                row(choice.title, count: choice.count, id: choice.id)
            }
        }
        .accessibilityIdentifier("spark.subscription.pending.sources")
    }

    private func row(_ title: String, count: Int, id: Feed.ID?) -> some View {
        let active = sources.selection == id
        let amount = count.formatted()
        let value = sources.kind == "播客" ? t("\(amount) 期", amount) : t("\(amount) 篇", amount)
        return Button { sources.choose(id) } label: {
            HStack(spacing: 10) {
                Text(verbatim: title).font(.subheadline.weight(active ? .semibold : .regular))
                    .foregroundStyle(Color.tone(active ? .accent : .ink))
                Spacer(minLength: 0)
                Text(verbatim: value).font(.footnote).monospacedDigit()
                    .foregroundStyle(Color.tone(active ? .accent : .muted))
            }
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .frame(minHeight: 44)
            .contentShape(.rect)
            .background(active ? Color.tone(.accent).opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

struct Rule: View {
    var body: some View { Color.tone(.rule).frame(height: 1).accessibilityHidden(true) }
}

private struct ShelfLinks: View {
    let connection: Connection
    @Environment(Place.self) private var place
    @Environment(SparkChrome.self) private var chrome

    @Environment(Vault.self) private var vault
    @Environment(CatalogState.self) private var catalog

    var body: some View {
        if connection.hasLists {
            title("收藏")
            row("星标", "star.fill", .sparkStar, ShelfFilter(list: .starred))
            row("稍后再读", "bookmark.fill", .tone(.signal), ShelfFilter(list: .later))
            row("读书笔记", "square.and.pencil", .sparkAmber, ShelfFilter(list: .notes))
            row("最近阅读", "clock", .sparkGreen, ShelfFilter(list: .recent))
            Rule().padding(.vertical, 12)
        }
        title("书架")
        if connection.hasFilters {
            row("剪藏", "scissors", .tone(.accent), ShelfFilter(category: "剪藏"))
            row("随手记", "pencil", .sparkAmber, ShelfFilter(category: "随手记"))
            row("会议", "calendar", .sparkGreen, ShelfFilter(category: "会议"))
            row("播客", "mic", .sparkPurple, ShelfFilter(category: "播客"))
            row("论文", "doc.text", .tone(.accent), ShelfFilter(category: "论文"))
            row("信息", "newspaper", .sparkGreen, ShelfFilter(category: "信息"))
            row("报告", "chart.bar", .sparkPurple, ShelfFilter(category: "报告"))
        }
        Rule().padding(.vertical, 12)
        if connection.isLocal {
            Button {
                chrome.drawer = false
                catalog.source = nil
                place.keptSteps = nil
                place.steps = GatheredSteps()
                (place.tab, place.base, place.shelf, place.visit, place.topics, place.vault) = (.shelf, nil, nil, nil, false, true)
            } label: {
                Label(vault.isOpen ? "保险箱 · 已解锁" : "保险箱 · 已锁定", systemImage: vault.isOpen ? "lock.open" : "lock")
                    .font(.callout).frame(maxWidth: .infinity, minHeight: 45, alignment: .leading)
                    .contentShape(.rect)
            }.buttonStyle(.plain)
            Rule().padding(.vertical, 12)
        }
        row("全部资料", "books.vertical", .tone(.signal), ShelfFilter())
        if connection.hasFilters {
            row("简报", "sun.max", .sparkAmber, ShelfFilter(category: "简报"))
        }
        PlaceMenu(connection: connection).font(.subheadline)
    }

    private func title(_ value: String) -> some View {
        Text(value).font(.headline).frame(minHeight: 44).accessibilityAddTraits(.isHeader)
    }

    private func row(_ title: String, _ icon: String, _ color: Color, _ base: ShelfFilter) -> some View {
        let active = place.tab == .shelf && !place.vault && !place.topics && (place.base ?? ShelfFilter()) == base
        return Button {
            chrome.drawer = false
            catalog.source = nil
            place.keptSteps = nil
            place.steps = GatheredSteps()
            place.searching = false
            place.search = connection.list(base).query
            place.open(base)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon).foregroundStyle(color).frame(width: 20).accessibilityHidden(true)
                Text(title).foregroundStyle(Color.tone(active ? .accent : .ink))
            }
            .font(.callout).frame(maxWidth: .infinity, minHeight: 45, alignment: .leading)
            .background(active ? Color.tone(.side) : .clear, in: RoundedRectangle(cornerRadius: 9))
            .contentShape(.rect)
        }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
    }
}
