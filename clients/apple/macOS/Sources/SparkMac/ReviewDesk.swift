import AppKit
import SparkMobile
import SparkCore
import SwiftUI

/// The pages under 「复盘」.
struct ReviewDesk: View {
    @Bindable var workspace: Workspace
    let relationIndex: ContentRelationIndex
    @State private var facts = ReviewFacts()
    @State private var organizing = false

    private struct FactsKey: Equatable {
        let generation: UUID?
        /// The list of changes is cut off, so its length stops growing while its first entry does not.
        let changes: UUID?
        let merged: [String: String]?
        let place: ReviewPlace
    }

    var body: some View {
        let place = workspace.reviewPlace
        let spot = workspace.reviewSpots(place)
        Group {
            switch place {
            case .page(let page): ReviewPages(workspace: workspace, facts: facts, page: page, relationIndex: relationIndex, spot: spot) { organizing = true }
            case .ask:
                if let jobs = workspace.jobs, workspace.isLocal {
                    AskPage(workspace: workspace, jobs: jobs, relationIndex: relationIndex, spot: spot)
                } else { SampleAskPage(workspace: workspace, spot: spot) }
            case .topic(let name): TopicPage(workspace: workspace, name: name, spot: spot)
            case .marks(let name): MarksPage(workspace: workspace, facts: facts, name: name, spot: spot)
            case .report(let id):
                if let jobs = workspace.jobs, let draft = jobs.review.reports.first(where: { $0.id == id }) {
                    ReportPage(workspace: workspace, jobs: jobs, draft: draft, facts: facts, spot: spot)
                } else { ReviewPages(workspace: workspace, facts: facts, page: .reports, relationIndex: relationIndex, spot: spot) { organizing = true } }
            }
        }
        .id(place)
        .task(id: FactsKey(generation: workspace.local?.generation, changes: workspace.jobs?.organization.history.first?.id,
                           merged: workspace.jobs?.organization.merged, place: place)) { facts = ReviewFacts(workspace) }
        .onAppear { workspace.jobs?.review.visible = true }
        .onDisappear { workspace.jobs?.review.visible = false }
        .sheet(isPresented: $organizing) {
            if let jobs = workspace.jobs { OrganizationSheet(ws: workspace, jobs: jobs) }
        }
    }
}

/// 「概览」, 「读书笔记」, 「复盘报告」 and 「主题」.
private struct ReviewPages: View {
    @Environment(ReaderPreferences.self) private var prefs
    let workspace: Workspace
    let facts: ReviewFacts
    let page: ReviewPage
    let relationIndex: ContentRelationIndex
    let spot: ScrollSpot
    let organize: () -> Void
    @State private var passage = Int(Date.now.timeIntervalSince1970 / 86_400)
    @State private var filter = "全部"
    @State private var shown = 40
    @State private var words = ""
    @State private var copied = false
    @State private var allRoundups = false
    @State private var exporter = NotesExporter()

    var body: some View {
        PageFrame(spot: spot) { shape in
            PageTitle("复盘")
            Section {
                switch page {
                case .overview: overview
                case .notes: notes
                case .reports: reports
                case .topics: topics
                }
                if !shape.hasColumn { VStack(alignment: .leading, spacing: 0) { side }.padding(.top, 44) }
            } header: {
                PageTabs(names: ReviewPage.allCases.map(\.rawValue),
                         choice: Binding { page.rawValue } set: { workspace.show(.page(ReviewPage(rawValue: $0) ?? .overview)) })
            }
        } side: { side }
        .notesExport(exporter)
    }

    // MARK: 概览

    @ViewBuilder private var overview: some View {
        if let week = facts.week {
            PageStatus(text: "近 7 天，阅读 \(week.articleIDs.count) 篇，划线 \(facts.weekMarks) 处") {}
        }
        if let jobs = workspace.jobs {
            AskBox(workspace: workspace, jobs: jobs, relationIndex: relationIndex).padding(.top, 14)
            if workspace.isLocal {
                PageHeading(text: "研究") { PageLink("打开") { workspace.open(project: ProjectsPage.route) } }
                Text(jobs.review.pending && jobs.review.deepSession != nil ? jobs.review.step : "主题研究、关注的名称和长期项目").font(.system(size: 14.5)).foregroundStyle(Theme.muted).lineLimit(2)
            }
        } else { SampleAskBox(workspace: workspace).padding(.top, 14) }
        if let topic = facts.marked.first(where: { workspace.jobs?.organization.isWrong($0.name) != true }) {
            PageHeading(text: topic.name) { PageLink("查看划线") { workspace.show(.marks(topic.name)) } }
            HStack(spacing: 10) {
                Text("划线最多的主题，共 \(topic.count) 处").font(.system(size: 14.5)).foregroundStyle(Theme.muted)
                if let jobs = workspace.jobs {
                    PageLink("不准确") { change(jobs) { $0.callWrong(topic.name) } }.accessibilityLabel("\(topic.name)这个主题不准确，先不显示")
                }
            }
        }
        if !facts.marks.isEmpty {
            let shown = facts.marks[abs(passage) % facts.marks.count]
            PageHeading(text: "往期划线") { if facts.marks.count > 1 { PageLink("换一条") { passage = nextPassage() } } }
            PassageLine(workspace: workspace, article: shown.article, extract: shown.extract, large: true)
            Text(shown.article.title + "，" + shown.article.dateLabel).font(.system(size: 13)).foregroundStyle(Theme.muted).padding(.top, 4)
        }
        PageHeading("快速复盘")
        kinds
        ColumnLine(title: "回看之前的判断", detail: "选择时间范围，对照后来的资料") { make(.claims) }.padding(.top, 8)
        let reports = history
        if !reports.isEmpty {
            PageHeading(text: "最近报告") { PageLink("全部") { workspace.show(.page(.reports)) } }
            ForEach(reports.prefix(3)) { ArticleLine(workspace: workspace, article: $0).placed($0.id) }
        }
    }

    private func nextPassage() -> Int {
        let count = facts.marks.count, now = abs(passage) % count
        let next = Int.random(in: 0..<count - 1)
        return next >= now ? next + 1 : next
    }

    // MARK: 读书笔记

    private var rows: [ReviewFacts.Noted] {
        switch filter {
        case "有批注": facts.noted.filter(\.hasComment)
        case "本次复盘": facts.noted.filter { workspace.selection.contains($0.id) }
        default: facts.noted
        }
    }

    @ViewBuilder private var notes: some View {
        let rows = rows
        PageStatus(text: "\(rows.count) 篇，\(rows.reduce(0) { $0 + $1.marks.count }) 处划线") {
            PageChoice(names: ["全部", "有批注"] + (workspace.selection.isEmpty ? [] : ["本次复盘"]), choice: $filter)
            if !rows.isEmpty {
                PageLink(copied ? "已复制" : "复制 Markdown") { copied = NotesExporter.copy(rows) }
            }
        }
        .onChange(of: filter) { copied = false }
        if filter == "本次复盘" {
            let common = ReviewFacts.ranked(rows.map { ($0.article.tags, 1) }).filter { $0.count > 1 }.prefix(6)
            if !common.isEmpty {
                Text("共同主题：" + common.map { "\($0.name) \($0.count) 篇" }.joined(separator: "，")).font(.system(size: 14)).foregroundStyle(Theme.muted).padding(.top, 8)
            }
        }
        ForEach(rows) { NotedArticle(workspace: workspace, row: $0, commentsOnly: filter == "有批注", exporter: exporter).placed($0.id) }
        if rows.isEmpty { Text(filter == "全部" ? "阅读时划线、写批注或读后感，会列在这里。" : "没有符合条件的笔记").foregroundStyle(Theme.muted).padding(.vertical, 18) }
    }

    // MARK: 复盘报告

    private var history: [Article] {
        workspace.articles.filter { $0.kind == "报告" }.sorted { ($0.modified ?? .distantPast) > ($1.modified ?? .distantPast) }
    }

    private func make(_ kind: ReportDraft.Kind) {
        if workspace.isLocal { workspace.makeReport(ReportDraft(kind, topic: kind == .topic ? facts.recent.first?.name ?? facts.topics.first?.name ?? "" : "")) }
        else { workspace.previewTitle = kind.rawValue }
    }

    /// The four short ways to a report. 「概览」 has them as well, as on the phone.
    private var kinds: some View {
        let kinds = ReportDraft.Kind.offered
        return Grid(horizontalSpacing: 14, verticalSpacing: 14) {
            ForEach([0, 2], id: \.self) { row in
                GridRow { ForEach(kinds[row..<row + 2], id: \.self) { kind in ReportKindButton(kind: kind) { make(kind) } } }
            }
        }.padding(.top, 10)
    }

    @ViewBuilder private var reports: some View {
        kinds
        ReportKindButton(kind: .long) {
            if workspace.isLocal { workspace.makeReport(ReportDraft(.long)) }
            else { workspace.previewTitle = ReportDraft.Kind.long.rawValue }
        }.padding(.top, 14)
        if workspace.isLocal, !workspace.selection.isEmpty {
            PageStatus(text: "本次复盘选了 \(workspace.selection.count) 篇资料") {
                PageLink("写成长报告") { workspace.makeReport(ReportDraft(.long, picked: workspace.selectedMaterials.map(\.id))) }
                PageLink("整理成报告") { workspace.makeReport(ReportDraft(.picked, picked: workspace.selectedMaterials.map(\.id))) }
            }.padding(.top, 10)
        }
        let open = (workspace.jobs?.review.reports ?? []).filter { $0.stage != .choosing || $0.isWorthKeeping }
        if !open.isEmpty {
            PageHeading("草稿")
            ForEach(open) { draft in
                ReportDraftLine(draft: draft) { workspace.show(.report(draft.id)) }
            }
        }
        let roundups = workspace.articles.filter(\.isRoundup).sorted { ($0.modified ?? .distantPast) > ($1.modified ?? .distantPast) }
        if !roundups.isEmpty {
            PageHeading(text: "主题综述") {
                if roundups.count > 3 { PageLink(allRoundups ? "收起" : "全部 \(roundups.count) 篇") { allRoundups.toggle() } }
            }
            ForEach(roundups.prefix(allRoundups ? roundups.count : 3)) { ArticleLine(workspace: workspace, article: $0).placed($0.id) }
        }
        let history = history
        PageHeading(text: "历史报告") { Text("\(history.count) 篇").font(.system(size: 13)).foregroundStyle(Theme.muted) }
        ForEach(history) { report in
            ArticleLine(workspace: workspace, article: report, extra: append(to: report)).placed(report.id)
        }
        if history.isEmpty { Text("还没有报告").foregroundStyle(Theme.muted).padding(.vertical, 18) }
    }

    /// Adds the articles chosen on the shelf to a report of one file.
    private func append(to report: Article) -> (title: String, symbol: String, action: () -> Void)? {
        guard workspace.isLocal, !workspace.selection.isEmpty, report.documents.count == 1,
              ReviewPermission.forArticle(report, localLibrary: true) != .readOnly else { return nil }
        return ("追加本次复盘的资料", "text.append", {
            workspace.makeReport(ReportDraft(.picked, picked: workspace.selectedMaterials.map(\.id), target: report))
        })
    }

    // MARK: 主题

    @ViewBuilder private var topics: some View {
        let grid = [GridItem(.adaptive(minimum: 220), spacing: 28)]
        PageStatus(text: "\(facts.topics.count) 个主题") {
            if workspace.jobs != nil { PageLink("整理资料", action: organize) }
        }
        if !facts.recent.isEmpty {
            PageHeading("近 30 天")
            LazyVGrid(columns: grid, alignment: .leading, spacing: 0) {
                ForEach(facts.recent) { topic in ColumnLine(title: topic.name, detail: "新增 \(topic.count) 篇") { workspace.show(.topic(topic.name)) }.padding(.horizontal, 10) }
            }.padding(.horizontal, -10)
        }
        let query = words.trimmingCharacters(in: .whitespaces)
        let several = facts.topics.filter { query.isEmpty ? $0.count > 1 : $0.name.localizedCaseInsensitiveContains(query) }
        PageHeading(text: "全部主题") {
            TextField("搜索主题", text: $words).textFieldStyle(.roundedBorder).frame(width: 200).accessibilityIdentifier("review.topics.search")
        }
        LazyVGrid(columns: grid, alignment: .leading, spacing: 0) {
            ForEach(several.prefix(shown)) { topic in ColumnLine(title: topic.name, detail: "\(topic.count) 篇") { workspace.show(.topic(topic.name)) }.padding(.horizontal, 10) }
        }.padding(.horizontal, -10)
        if several.isEmpty { Text(query.isEmpty ? "还没有主题" : "没有找到").foregroundStyle(Theme.muted).padding(.vertical, 18) }
        let single = query.isEmpty ? facts.topics.filter { $0.count == 1 }.count : 0
        if several.count > shown || single > 0 {
            HStack(spacing: 16) {
                if several.count > shown { PageLink("继续显示，还有 \(several.count - shown) 个") { shown += 80 } }
                Spacer(minLength: 0)
                if single > 0 { Text("另有 \(single) 个主题只有 1 篇，可以搜索").font(.system(size: 13)).foregroundStyle(Theme.muted) }
            }.padding(.top, 12)
        }
    }

    // MARK: The right column

    @ViewBuilder private var side: some View {
        switch page {
        case .topics: alike
        case .overview:
            InvestmentDue(workspace: workspace)
            marked
            if let week = facts.week, !week.articleIDs.isEmpty {
                ColumnRule()
                ColumnHeading("近 7 天阅读")
                ReviewReadingChart(activity: week, calendar: .autoupdatingCurrent).padding(.top, 8)
            }
        default: marked
        }
    }

    @ViewBuilder private var marked: some View {
        ColumnHeading("划线最多的主题")
        let shown = facts.marked.filter { workspace.jobs?.organization.isWrong($0.name) != true }
        ForEach(shown.prefix(6)) { topic in ColumnLine(title: topic.name, detail: "\(topic.count) 处") { workspace.show(.marks(topic.name)) } }
        if shown.isEmpty { Text("暂无").font(.system(size: 13)).foregroundStyle(Theme.muted) }
        if let jobs = workspace.jobs {
            ForEach(jobs.organization.wrongNow(), id: \.self) { name in
                HStack(spacing: 8) {
                    Text("\(name)，暂不显示").font(.system(size: 13)).foregroundStyle(Theme.muted).lineLimit(1)
                    Spacer(minLength: 0)
                    PageLink("撤销") { change(jobs) { $0.allowAgain(name) } }.accessibilityLabel("重新显示\(name)")
                }.frame(minHeight: 34)
            }
        }
    }

    @ViewBuilder private var alike: some View {
        if let jobs = workspace.jobs {
            TopicMerge(jobs: jobs, names: facts.topics.map(\.name))
        }
        ColumnHeading("相近主题")
        let listed = facts.alike.filter { workspace.jobs?.organization.isApart($0.name, $0.other) != true }
        ForEach(listed.prefix(12), id: \.other) { pair in
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(pair.name).font(.system(size: 14)).lineLimit(1)
                    Text(pair.other).font(.system(size: 12.5)).foregroundStyle(Theme.muted).lineLimit(1)
                }
                Spacer(minLength: 0)
                if let jobs = workspace.jobs {
                    PageLink("合并") { change(jobs) { $0.merge(pair.other, into: pair.name) } }.accessibilityLabel("把\(pair.other)合并到\(pair.name)")
                    PageLink("不是同一个") { change(jobs) { $0.setApart(pair.name, pair.other, true) } }.accessibilityLabel("\(pair.name)和\(pair.other)不是同一个")
                }
            }.frame(minHeight: 44)
        }
        if listed.isEmpty { Text("暂无").font(.system(size: 13)).foregroundStyle(Theme.muted) }
        if let jobs = workspace.jobs, let apart = jobs.organization.apart, !apart.isEmpty {
            ColumnRule()
            ColumnHeading("不是同一个")
            ForEach(apart, id: \.self) { key in
                let names = key.components(separatedBy: "\n")
                if names.count == 2 {
                    HStack(spacing: 8) {
                        Text("\(names[0])，\(names[1])").font(.system(size: 13)).foregroundStyle(Theme.muted).lineLimit(2)
                        Spacer(minLength: 0)
                        PageLink("撤销") { change(jobs) { $0.setApart(names[0], names[1], false) } }.accessibilityLabel("重新列出\(names[0])和\(names[1])")
                    }.frame(minHeight: 34)
                }
            }
        }
        if let jobs = workspace.jobs, let merged = jobs.organization.merged, !merged.isEmpty {
            ColumnRule()
            ColumnHeading("已合并")
            ForEach(merged.sorted { $0.key < $1.key }, id: \.key) { old, now in
                HStack(spacing: 8) {
                    Text("\(old)，归入\(now)").font(.system(size: 13)).foregroundStyle(Theme.muted).lineLimit(2)
                    Spacer(minLength: 0)
                    PageLink("分开") { change(jobs) { $0.separate(old) } }.accessibilityLabel("把\(old)和\(now)分开")
                }.frame(minHeight: 34)
            }
        }
    }

    private func change(_ jobs: LibraryJobs, _ work: (inout Organization) -> Void) {
        // Another window of the same library may have changed it since.
        var state = jobs.latestOrganization()
        work(&state)
        jobs.organization = state
    }
}

/// A few names of which one is chosen, in the line under the title.
struct PageChoice: View {
    @Environment(ReaderPreferences.self) private var prefs
    let names: [String]
    @Binding var choice: String

    var body: some View {
        HStack(spacing: 2) {
            ForEach(names, id: \.self) { name in
                Button { choice = name } label: {
                    Text(name).font(.system(size: 13.5, weight: name == choice ? .semibold : .regular))
                        .foregroundStyle(name == choice ? prefs.accent : Theme.muted)
                        .lineLimit(1).fixedSize().padding(.horizontal, 10).frame(height: 28)
                        .background(name == choice ? Theme.soft : .clear, in: Capsule()).contentShape(Capsule())
                }
                .buttonStyle(.plain).accessibilityAddTraits(name == choice ? .isSelected : [])
                .accessibilityIdentifier("page.choice." + name)
            }
        }
    }
}

/// The button of a page: light grey with the words in the accent colour.
struct PageButton: View {
    @Environment(ReaderPreferences.self) private var prefs
    @Environment(\.isEnabled) private var enabled
    let title: String
    let action: () -> Void

    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(enabled ? prefs.accent : Theme.muted)
                .lineLimit(1).fixedSize().padding(.horizontal, 16).frame(height: 34)
                .background(Theme.soft, in: .rect(cornerRadius: 9)).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

private struct ReportKindButton: View {
    @Environment(ReaderPreferences.self) private var prefs
    let kind: ReportDraft.Kind
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                Text(kind.rawValue).font(.system(size: 16, weight: .semibold)).foregroundStyle(hovered ? prefs.accent : Theme.ink)
                Text(kind.detail).font(.system(size: 13)).foregroundStyle(Theme.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 14)
            .background(Theme.soft, in: .rect(cornerRadius: 12)).contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovered = $0 }.accessibilityIdentifier("review.make." + kind.rawValue)
    }
}

private struct ReportDraftLine: View {
    let draft: ReportDraft
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 5) {
                Text(draft.stage == .draft ? draft.title : draft.heading + (draft.subject.isEmpty || draft.kind != .long ? "" : "：" + draft.subject)).font(.system(size: 17, weight: .semibold))
                Text(draft.stage == .choosing ? "还没有写成" : "\(draft.used.count) 篇资料，" + (draft.stage == .running ? "正在生成" : "未保存")).font(.system(size: 13)).foregroundStyle(Theme.muted)
            }
            .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 14).contentShape(Rectangle())
        }
        .buttonStyle(.plain).overlay(alignment: .bottom) { Theme.rule.frame(height: 1) }
        .accessibilityIdentifier("review.report.ready")
    }
}

/// The projects with something to look at again.
private struct InvestmentDue: View {
    let workspace: Workspace

    var body: some View {
        let rows = workspace.research.active.compactMap { entry -> (id: String, name: String, count: Int)? in
            let review = entry.project.review(on: InvestmentClock.day(InvestmentStore.today, in: entry.project.info.zone), viewer: entry.me)
            let count = review.signals.count + review.due.count
            return count == 0 ? nil : (entry.id, entry.project.info.name, count)
        }
        if !rows.isEmpty {
            ColumnHeading("待复核")
            ForEach(rows, id: \.id) { row in ColumnLine(title: row.name, detail: "\(row.count) 项") { workspace.open(project: row.id) } }
            ColumnRule()
        }
        Color.clear.frame(height: 0).task { await workspace.research.reloadIfOld() }
    }
}

// MARK: Notes

/// One highlight, comment or reflection. It opens the article at its place.
struct PassageLine: View {
    @Environment(ReaderPreferences.self) private var prefs
    let workspace: Workspace
    let article: Article
    let extract: ReviewExtract
    var large = false
    @State private var hovered = false
    @State private var expanded = false

    var body: some View {
        let size: CGFloat = large ? 19 : 15.5
        let all = QuoteMarkup.blocks(extract.text)
        let folded = QuoteMarkup.folded(all, characters: large ? 180 : 240)
        VStack(alignment: .leading, spacing: 0) {
            Button { workspace.cite(article, extract) } label: {
                HStack(alignment: .top, spacing: 12) {
                    Circle().fill(Theme.dot).frame(width: 7, height: 7).padding(.top, size * 0.45)
                    VStack(alignment: .leading, spacing: 8) {
                        if extract.label == "读后感" { Text("读后感").font(.system(size: 13)).foregroundStyle(Theme.muted) }
                        QuoteWords(blocks: expanded ? all : folded.blocks, size: size).foregroundStyle(Theme.ink)
                        if !extract.comment.isEmpty { CommentBox(text: extract.comment, size: size - 1.5) }
                    }
                }
                .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 10).padding(.horizontal, 8)
                .background(hovered ? Theme.hover : .clear, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).onHover { hovered = $0 }.help("返回原文")
            if folded.cut {
                Button(expanded ? "收起" : "展开") { expanded.toggle() }
                    .buttonStyle(.plain).font(.system(size: 13, weight: .semibold)).foregroundStyle(prefs.accent)
                    .padding(.leading, 27).padding(.bottom, 6)
            }
        }
        // The dot stays in line with the title above, and the grey reaches a little past it.
        .padding(.horizontal, -8)
    }
}

private struct NotedArticle: View {
    @Environment(ReaderPreferences.self) private var prefs
    let workspace: Workspace
    let row: ReviewFacts.Noted
    var commentsOnly = false
    var exporter: NotesExporter?

    var body: some View {
        let article = row.article
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Button { workspace.open(article) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(article.title).font(.system(size: 17, weight: .semibold))
                        Text(ArticleLine.facts(article)).font(.system(size: 13)).foregroundStyle(Theme.muted)
                    }.multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain)
                Menu {
                    Button(workspace.selection.contains(article.id) ? "从本次复盘移除" : "加入本次复盘") { workspace.toggleMaterial(article) }
                    if let exporter, !article.documents.isEmpty {
                        Button("导出含批注的 Markdown…") { exporter.export(article, workspace) }.disabled(exporter.running)
                    }
                } label: { ToolbarIcon(symbol: "ellipsis").foregroundStyle(Theme.muted).frame(width: 30, height: 30).contentShape(Rectangle()) }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().accessibilityLabel("更多，" + article.title)
            }
            .padding(.bottom, 6)
            let extracts = commentsOnly ? row.extracts.filter { !$0.comment.isEmpty || $0.label == "读后感" } : row.extracts
            ForEach(extracts.indices, id: \.self) { PassageLine(workspace: workspace, article: article, extract: extracts[$0]) }
            if !article.remark.isEmpty { Text("备注：" + article.remark).font(.system(size: 14.5)).foregroundStyle(Theme.muted).padding(.vertical, 8) }
        }
        .padding(.top, 28).padding(.bottom, 20)
        .overlay(alignment: .bottom) { Theme.rule.frame(height: 1) }
    }
}

/// The highlights in the articles of one topic.
private struct MarksPage: View {
    let workspace: Workspace
    let facts: ReviewFacts
    let name: String
    let spot: ScrollSpot

    var body: some View {
        let rows = facts.noted.filter { $0.article.tags.contains(name) && !$0.marks.isEmpty }
        PageFrame(spot: spot) { shape in
            PageTitle(name)
            PageStatus(text: "\(rows.reduce(0) { $0 + $1.marks.count }) 处划线") { PageLink("全部文章") { workspace.show(.topic(name)) } }
            ForEach(rows) { NotedArticle(workspace: workspace, row: $0).placed($0.id) }
            if !shape.hasColumn { VStack(alignment: .leading, spacing: 0) { side }.padding(.top, 44) }
        } side: { side }
    }

    @ViewBuilder private var side: some View {
        ColumnHeading("划线最多的主题")
        ForEach(facts.marked.prefix(8)) { topic in ColumnLine(title: topic.name, detail: "\(topic.count) 处") { workspace.show(.marks(topic.name)) } }
    }
}

private struct TopicPage: View {
    let workspace: Workspace
    let name: String
    let spot: ScrollSpot

    var body: some View {
        let articles = workspace.articles.filter { $0.tags.contains(name) }.sorted { ($0.modified ?? .distantPast) > ($1.modified ?? .distantPast) }
        let related = ReviewFacts.ranked(articles.lazy.map { ($0.tags.filter { $0 != name }, 1) }).prefix(12)
        PageFrame(spot: spot) { shape in
            PageTitle(name)
            PageStatus(text: "\(articles.count) 篇") {
                if workspace.isLocal, !articles.isEmpty { PageLink("生成来龙去脉") { workspace.makeReport(ReportDraft(.topic, topic: name)) } }
            }
            ForEach(articles) { ArticleLine(workspace: workspace, article: $0).placed($0.id) }
            if articles.isEmpty { Text("没有这个主题的文章").foregroundStyle(Theme.muted).padding(.vertical, 18) }
            if !shape.hasColumn { VStack(alignment: .leading, spacing: 0) { side(Array(related)) }.padding(.top, 44) }
        } side: { side(Array(related)) }
    }

    @ViewBuilder private func side(_ related: [ReviewFacts.Topic]) -> some View {
        ColumnHeading("相关主题")
        ForEach(related) { topic in ColumnLine(title: topic.name, detail: "\(topic.count) 篇") { workspace.show(.topic(topic.name)) } }
        if related.isEmpty { Text("暂无").font(.system(size: 13)).foregroundStyle(Theme.muted) }
    }
}
