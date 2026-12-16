import SwiftUI

struct TodayView: View {
    @Bindable var workspace: Workspace
    @Environment(ReaderPreferences.self) private var prefs
    let wide: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 25) {
                HStack {
                    Text("今天").font(.system(size: 35, weight: .bold)).offset(y: -2).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Text(workspace.isLocal ? Date.now.formatted(.dateTime.month().day().weekday(.wide).locale(Locale(identifier: "zh_CN"))) : "12 月 15 日　星期二").foregroundStyle(Theme.muted)
                }.frame(minHeight: 45)
                HStack(alignment: .top, spacing: 0) {
                    VStack(alignment: .leading, spacing: 0) {
                        if workspace.isLocal {
                            LocalBrief(workspace:workspace)
                            if !wide && workspace.canResume { ContinueReading(workspace: workspace).padding(.top, 22) }
                        } else if workspace.quietDay {
                            Text("关注的主题今天暂无重要变化。").foregroundStyle(Theme.muted)
                            ContinueReading(workspace: workspace, featured: true).padding(.vertical, 18)
                        } else {
                            DailyBrief(workspace: workspace)
                            if !wide { ContinueReading(workspace: workspace).padding(.top, 22) }
                        }
                        rule.padding(.top, workspace.briefRead ? 18 : 16)
                        Text("最新更新").font(.system(size: 18, weight: .bold)).padding(.top, 26)
                            .accessibilityAddTraits(.isHeader)
                        SectionTabs(categories: workspace.isLocal ? Article.categories : ["全部","信息","会议","论文","播客","剪藏"], choice: $workspace.todayCategory)
                            .padding(.top, 12).padding(.bottom, 10)
                        let updates = workspace.updates
                        if workspace.isLocal && updates.isEmpty { Text("暂无资料").foregroundStyle(Theme.muted) }
                        LazyVStack(spacing:0) {
                            ForEach(updates) { article in ResultRow(workspace: workspace, article: article).id(article.id) }
                        }.scrollTargetLayout()
                        if !wide { notes.padding(.top, 28) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    .scrollTargetLayout()
                    .accessibilityElement(children: .contain)
                    if wide {
                        Rectangle().fill(Theme.rule).frame(width: 1).padding(.leading, 47).padding(.trailing, 31)
                        VStack(alignment: .leading, spacing: 31) {
                            if !workspace.quietDay && workspace.canResume { ContinueReading(workspace: workspace) }
                            notes
                        }.frame(width: 223).accessibilityElement(children: .contain)
                    }
                }
            }
            .padding(.horizontal, wide ? 52 : 28).padding(.vertical, 36)
            .frame(maxWidth: 1220, alignment: .leading).frame(maxWidth: .infinity)
        }.scrollIndicators(.never)
        .scrollPosition(id: $workspace.todayPosition)
        .onChange(of: workspace.todayCategory) { workspace.todayPosition = nil }
    }

    private var rule: some View { Rectangle().fill(Theme.rule).frame(height: 1) }

    private var notes: some View {
        VStack(alignment: .leading, spacing: 16) {
            if workspace.quietDay {
                Text("上次留下的问题").font(.system(size: 16, weight: .semibold))
                let question = workspace.previousQuestion
                Text(question).font(.custom("STSongti-SC-Regular", size: 17))
                    .lineSpacing(7).fixedSize(horizontal: false, vertical: true)
                Text("摘自 12 月 8 日的复盘").foregroundStyle(Theme.muted)
                Button {
                    workspace.resumeDiscussion()
                } label: {
                    HStack { SparkMark().frame(width: 17,height: 17); Text("继续讨论") }
                        .foregroundStyle(prefs.accent).frame(minHeight: 26)
                }.buttonStyle(.plain)
            }
            if workspace.isLocal && !workspace.canResume { Button("浏览本机资料") { workspace.go(.library) }.buttonStyle(.link) }
            Text("最近的复盘").font(.system(size: 16, weight: .bold)).padding(.top, workspace.quietDay ? 19 : 3)
            if let report = workspace.articles.first(where: { $0.kind == "报告" }) {
                Button { workspace.open(report) } label: {
                    VStack(alignment: .leading, spacing: 16) {
                        Text(report.dateLabel).foregroundStyle(Theme.muted)
                        Text(report.title).font(.system(size: 16, weight: .bold)).tracking(0.16)
                            .multilineTextAlignment(.leading).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
                    }
                }.buttonStyle(.plain).padding(.top, 3)
            }
        }.font(.system(size: 13))
    }
}
