import SwiftUI

struct TodayEvent: Identifiable {
    let date: String
    let title: String
    let article: Article
    var id: String { article.id }

    static func upcoming(_ articles: [Article], local: Bool, now: Date) -> [Self] {
        if !local {
            let samples = [("grid", "12 月 22 日", "供电计划交流会 · 关注并网"),
                           ("weekly", "12 月 28 日", "月度研究复盘")]
            return samples.compactMap { id, date, title in
                articles.first { $0.id == id }.map { Self(date: date, title: title, article: $0) }
            }
        }
        let today = Calendar.current.startOfDay(for: now)
        return articles.compactMap { item -> (Date, Article)? in
            guard let date = item.meta.eventDate, date >= today else { return nil }
            return (date, item)
        }.sorted { $0.0 < $1.0 }.prefix(2).map { date, article in
            Self(date: date.formatted(.dateTime.month().day().locale(Locale(identifier: "zh_CN"))),
                 title: article.title, article: article)
        }
    }
}

struct TodayEvents: View {
    let workspace: Workspace
    let events: [TodayEvent]

    var body: some View {
        let research = workspace.research.upcoming(on: .now).prefix(3)
        VStack(alignment: .leading, spacing: 0) {
            Text("近期事件").font(.system(size: 17, weight: .bold)).accessibilityAddTraits(.isHeader)
                .padding(.bottom, 16)
            if events.isEmpty && research.isEmpty {
                Text("暂无近期事件").foregroundStyle(Theme.muted).padding(.vertical, 10)
            }
            ForEach(events) { event in
                Button { workspace.open(event.article) } label: {
                    TodayLink(title: event.date, detail: event.title)
                }.buttonStyle(.plain)
                Rectangle().fill(Theme.rule).frame(height: 1)
            }
            ForEach(research) { event in
                Button {
                    workspace.research.tabs[event.project] = .calendar
                    workspace.open(project: event.project, fresh: true)
                } label: {
                    TodayLink(title: event.date, detail: event.name + " · " + event.title)
                }.buttonStyle(.plain)
                Rectangle().fill(Theme.rule).frame(height: 1)
            }
        }.padding(.top, 3).frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct TodayResume: View {
    let workspace: Workspace
    let article: Article

    var body: some View {
        let progress = workspace.progress[article.id]
        VStack(alignment: .leading, spacing: 14) {
            Text("继续阅读").font(.system(size: 17, weight: .bold)).accessibilityAddTraits(.isHeader)
            Button {
                workspace.open(article, paragraph: workspace.readPositions[article.id] ?? (article.id == "grid" ? 1 : nil))
            } label: {
                TodayLink(title: article.title, detail: progress.map { "已读 \($0)% · 接着读" } ?? "接着读")
                    .padding(.top, 10)
            }.buttonStyle(.plain)
            Rectangle().fill(Theme.rule).frame(height: 1)
        }
    }
}

private struct TodayLink: View {
    let title: String
    let detail: String

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.system(size: 14, weight: .semibold)).lineSpacing(5).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                Text(detail).font(.system(size: 13)).foregroundStyle(Theme.muted).lineLimit(2)
            }.multilineTextAlignment(.leading)
            Spacer(minLength: 2)
            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(Theme.muted).accessibilityHidden(true)
        }.frame(minHeight: 69).contentShape(Rectangle())
    }
}

struct TodayFilters: View {
    @Environment(ReaderPreferences.self) private var prefs
    @Binding var choice: String
    static var compactRows: [[String]] {
        [Array(Article.shelfTabs.prefix(4)), Array(Article.shelfTabs.dropFirst(4))]
    }

    static func categoryIdentifier(_ kind: String) -> String {
        "today.category.\(kind)"
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            row(Article.shelfTabs)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Self.compactRows, id: \.self) { kinds in
                    row(kinds)
                }
            }
        }
    }

    private func row(_ kinds: [String]) -> some View {
        HStack(spacing: 6) {
            ForEach(kinds, id: \.self) { kind in
                let active = kind == choice
                Button { choice = kind } label: {
                    Text(kind).font(.system(size: 14, weight: .medium))
                        .foregroundStyle(active ? prefs.accent : Theme.ink)
                        .frame(minWidth: 46, minHeight: 38)
                        .contentShape(Rectangle())
                        .overlay(alignment: .bottom) {
                            if active { Rectangle().fill(prefs.signal).frame(height: 2) }
                        }
                }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
                    .accessibilityIdentifier(Self.categoryIdentifier(kind))
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }
}

struct TodayUpdate: View {
    let workspace: Workspace
    let article: Article
    @Environment(ReaderPreferences.self) private var prefs
    @State private var hovered = false

    var body: some View {
        Button { workspace.select(article) } label: {
            HStack(spacing: 16) {
                Text(article.kind).font(.system(size: 12)).foregroundStyle(Theme.muted)
                    .frame(minWidth: 41, minHeight: 27).background(Theme.sidebar, in: .rect(cornerRadius: 5))
                VStack(alignment: .leading, spacing: 5) {
                    Text(article.title).font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(hovered ? prefs.accent : Theme.ink).lineLimit(2).multilineTextAlignment(.leading)
                    Text([article.source, article.dateLabel].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.system(size: 13)).foregroundStyle(Theme.muted).lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(Theme.muted).accessibilityHidden(true)
            }.frame(minHeight: 75).contentShape(Rectangle())
        }.buttonStyle(.plain).help(article.summary).onHover { hovered = $0 }
        Rectangle().fill(Theme.rule).frame(height: 1)
    }
}
