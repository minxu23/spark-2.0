import SparkCore
import SwiftUI

/// 「值得关注」: each line says why it is there. It is found elsewhere. Here it is only shown.
struct TodayNoteworthy: View {
    let workspace: Workspace
    let watch: ChangeWatch
    @State private var all = false

    private enum Row: Identifiable {
        case judgement(ChangeWatch.Judgement, Article), item(Noteworthy.Item, Article), due(String)
        var id: String {
            switch self {
            case .judgement(let one, _): one.id
            case .item(let one, _): one.id
            case .due(let topic): "due:" + topic
            }
        }
    }

    var body: some View {
        let hidden = workspace.foldedIDs, articles = Dictionary(workspace.articles.map { ($0.id, $0) }, uniquingKeysWith: { one, _ in one })
        // What touches a judgement of one's own comes first.
        let rows = watch.openJudgements(hidden: hidden).compactMap { one in articles[one.source].map { Row.judgement(one, $0) } }
            + watch.due().map(Row.due) + watch.items(hidden: hidden).compactMap { one in articles[one.local].map { Row.item(one, $0) } }
        if !rows.isEmpty {
            PageHeading(text: "值得关注") { if rows.count > 5 { PageLink(all ? "收起" : "全部 \(rows.count) 条") { all.toggle() } } }
            ForEach(rows.prefix(all ? rows.count : 5)) { row in
                switch row {
                case .judgement(let one, let article):
                    line(article.title, one.proposal.reason) { workspace.open(article) } tools: {
                        PageLink("发起复核") { workspace.review(one) }
                        PageLink("已阅") { watch.decide(one) }
                        PageLink("明天再看") { watch.decide(one, postpone: Self.tomorrow) }
                    }
                case .item(let one, let article):
                    line(article.title, one.words) { watch.finish(one); workspace.open(article) } tools: {
                        PageLink("已阅") { watch.finish(one) }
                        PageLink("明天再看") { watch.postpone(one, until: Self.tomorrow) }
                    }
                case .due(let topic):
                    line(topic, "到了您设定的复核时间") { workspace.open(project: ProjectsPage.route, fresh: true) } tools: {
                        PageLink("已核对") { watch.finish(due: topic) }
                    }
                }
            }
        }
        if !watch.problem.isEmpty { Text(watch.problem).font(.system(size: 13)).foregroundStyle(Theme.muted).padding(.top, 8) }
    }

    private static var tomorrow: Date { Calendar.current.startOfDay(for: Calendar.current.date(byAdding: .day, value: 1, to: .now) ?? .now) }

    private func line(_ title: String, _ reason: String, action: @escaping () -> Void, @ViewBuilder tools: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: action) {
                Text(title).font(.system(size: 17, weight: .semibold)).lineSpacing(5).multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
            HStack(spacing: 16) {
                Text(reason).font(.system(size: 13)).foregroundStyle(Theme.muted)
                Spacer(minLength: 0)
                tools()
            }
        }
        .padding(.vertical, 14).overlay(alignment: .bottom) { Theme.rule.frame(height: 1) }
    }
}

extension Workspace {
    /// Opens the archive of the research that the new material may change.
    func review(_ judgement: ChangeWatch.Judgement) {
        brainSource = judgement.source
        brainReview = judgement.proposal.report
        open(project: ProjectsPage.route, fresh: true)
    }
}
