import SparkMobile
import SwiftUI

struct TodayEvent: Identifiable {
    let date: String
    let title: String
    let article: Article
    var id: String { article.id }

    static func upcoming(_ articles: [Article], local: Bool, now: Date) -> [Self] {
        if !local {
            let samples = [("grid", "12月22日", "供电计划交流会 · 关注并网"),
                           ("weekly", "12月28日", "月度研究复盘")]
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
    let inColumn: Bool

    var body: some View {
        let research = workspace.research.upcoming(on: .now).prefix(3)
        if !events.isEmpty || !research.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                if inColumn { ColumnRule(); ColumnHeading("近期事件") } else { PageHeading("近期事件") }
                ForEach(events) { event in
                    line(event.date, event.title) { workspace.open(event.article) }
                }
                ForEach(research) { event in
                    line(event.date, event.name + "，" + event.title) {
                        workspace.research.tabs[event.project] = .calendar
                        workspace.open(project: event.project, fresh: true)
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func line(_ date: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 14.5, weight: .semibold)).lineSpacing(4).lineLimit(3)
                Text(date).font(.system(size: 12.5)).foregroundStyle(Theme.muted).tightDigits()
            }
            .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 8).padding(.bottom, 10).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

struct TodayResume: View {
    @Environment(ReaderPreferences.self) private var prefs
    let workspace: Workspace
    let article: Article
    @State private var hovered = false

    var body: some View {
        let percent = min(100, max(0, workspace.progress[article.id] ?? 0))
        PageHeading("继续阅读")
        Button {
            workspace.open(article, paragraph: workspace.readPositions[article.id] ?? (article.id == "grid" ? 1 : nil))
        } label: {
            VStack(alignment: .leading, spacing: 12) {
                Text(article.title).font(.system(size: 17, weight: .semibold)).lineSpacing(5)
                    .foregroundStyle(hovered ? prefs.accent : Theme.ink)
                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                GeometryReader { bar in
                    Capsule().fill(Theme.rule).overlay(alignment: .leading) {
                        Capsule().fill(prefs.signal).frame(width: bar.size.width * CGFloat(percent) / 100)
                    }
                }.frame(height: 3)
            }
            .padding(.top, 12).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovered = $0 }
        .accessibilityLabel("继续阅读，" + article.title).accessibilityValue("已读\(percent)%")
    }
}
