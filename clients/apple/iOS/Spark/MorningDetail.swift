import SparkCore
import SparkMobile
import SwiftUI

struct MorningDetail: View {
    let connection: Connection
    let route: MorningRoute
    @Bindable var desk: MorningDesk
    @Environment(MobileSession.self) private var session
    @Environment(Inbox.self) private var inbox
    @Environment(Place.self) private var place
    @Environment(StudyCatalog.self) private var catalog
    @Environment(SparkChrome.self) private var chrome
    @Environment(\.sparkMargin) private var margin
    @Environment(\.sparkForm) private var form
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var category = ""
    @State private var metadata = [String: Episodes.StudySource]()
    @State private var locating: Int?
    @State private var approved: UUID?

    private var available: Bool {
        connection.isLocal && session.current === connection && phase == .active &&
            desk.source == MorningSource(connection)
    }
    private var report: ResearchArchive? {
        guard available, let current = desk.report(catalog), !desk.blocked.contains(current.id) else { return nil }
        return current
    }
    private var back: String {
        guard let index = desk.path.lastIndex(of: route), index > 0 else { return "今天" }
        return desk.path[index - 1].title
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button { dismiss() } label: {
                    HStack(spacing: 5) { Image(systemName: "chevron.left"); Text(back) }
                        .frame(minWidth: 44, minHeight: 44)
                }.foregroundStyle(Color.tone(.accent))
                Spacer()
                if form == .phone { SparkTools().padding(.trailing, -10) }
                else { Text(route.title).font(.footnote).foregroundStyle(Color.tone(.muted)) }
            }
            .font(.subheadline.weight(.medium)).padding(.horizontal, margin)
            .frame(minHeight: form == .phone ? 56 : form == .pad ? 48 : 58)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 17) {
                    if phase == .active, connection.isLocal, session.current === connection {
                        if route == .intake {
                            MorningIntake(connection: connection, inbox: inbox)
                            if report != nil {
                                Button("核对已入库资料的归并依据 →") { desk.open(.receipt, for: report) }.buttonStyle(RoomyButton())
                            }
                        } else if [.checks, .following, .settings].contains(route) {
                            MorningTracking(connection: connection, route: route, desk: desk, report: report)
                        } else if let report, approved == report.id {
                            content(report)
                        } else if report != nil || catalog.loading {
                            ProgressView()
                        } else {
                            Text("原段或档案已变化，请返回重新查证。")
                            Button("查看检查记录") { desk.open(.checks, for: nil) }.buttonStyle(RoomyButton())
                        }
                        if let problem = desk.problem { FormWords(problem) }
                        if ![MorningRoute.checks, .following, .settings].contains(route), let problem = desk.store?.problem {
                            FormWords(problem)
                            Button("重新读取跟踪设置") { desk.store?.reload() }.buttonStyle(RoomyButton())
                        }
                    }
                }
                .padding(.horizontal, margin).padding(.vertical, 17)
                .frame(maxWidth: form == .pad && chrome.rail ? .infinity : 804, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
        }
        .background(Color.tone(.paper))
        .sparkInlineHeader()
        .navigationBarBackButtonHidden()
        .task(id: report?.id) {
            approved = nil
            guard let report, let episodes = session.episodes else { return }
            guard await desk.verify(report, connection: connection, session: session),
                  !Task.isCancelled, available, self.report?.id == report.id else { return }
            approved = report.id
            guard [.materials, .change, .receipt, .discovery].contains(route), let ids = report.inputs?.ids else { return }
            let selected = Set(ids)
            let sources = try? await episodes.studySources()
            guard !Task.isCancelled, available, self.report?.id == report.id else { return }
            var result = [String: Episodes.StudySource]()
            for item in sources ?? [] where selected.contains(item.id) { result[item.id] = item }
            metadata = result
        }
        .task(id: locating) {
            guard let locating, let report else { return }
            await desk.locate(locating, report: report, connection: connection, session: session, place: place)
            self.locating = nil
        }
    }

    @ViewBuilder private func content(_ report: ResearchArchive) -> some View {
        switch route {
        case .passage:
            if let citation = desk.passage, citation.archive == report.id {
                MorningPassage(connection: connection, report: report, desk: desk, citation: citation)
                    .id(citation.target.id)
            } else {
                FormWords("请重新选择原段。")
                sourceList(report, indices: Array((report.excerpts ?? []).indices))
            }
        case .change:
            StudyLabel(text: report.affectedClaims.isEmpty ? "判断待复核" : "判断受到挑战", tone: .warm)
            let insights = ResearchDialogue.Page.insights.text(in: report.markdown).components(separatedBy: "\n")
            let heading = insights.first.flatMap { $0.hasPrefix("### ") ? String($0.dropFirst(4)) : nil }
            StudyTitle(text: heading ?? report.morningTitle)
            let origin = report.leadSource.flatMap { source(report, at: $0) }?.source
            description([report.created.dayWords, origin?.isEmpty == false ? origin ?? "" : report.studyTitle].joined(separator: " · "))
            if let comparison = MorningComparison(markdown: report.markdown) { comparison }
            StudyQuote(label: "原判断", text: report.versions?.changes.first?.before?.text ?? report.studyLead)
            let explanation = heading == nil ? report.morningSummary : report.readingLine(insights.dropFirst().joined(separator: " ")).prose
            if !explanation.isEmpty && explanation != report.studyLead { description(explanation) }
            StudyActions {
                if let index = report.leadSource {
                    Button("核对原段") { locating = index }.buttonStyle(StudyAction()).disabled(locating != nil)
                }
                Button("进入复盘 →") { review(report) }.buttonStyle(RoomyButton())
            }
            if !report.studyPending.isEmpty {
                Button("安排复核") {
                    let study = StudyDesk(archive: report.id, section: .overview, detail: .decisions)
                    study.reviewStep = .later
                    place.review = .study(study)
                    place.tab = .review
                }.buttonStyle(RoomyButton())
            }
            StudyHeading(text: "相关资料")
            sourceList(report, indices: Array((report.excerpts ?? []).indices))
            StudyActions {
                Button("收录新资料") { desk.open(.intake, for: report) }.buttonStyle(RoomyButton())
                Button("核对归并记录") { desk.open(.receipt, for: report) }.buttonStyle(RoomyButton())
            }
        case .discovery:
            if let index = report.backgroundSource {
                let origin = source(report, at: index)?.source ?? ""
                StudyLabel(text: "探索 · " + (origin.isEmpty ? "背景材料" : origin))
                StudyTitle(text: report.discoveryTitle)
                description(report.morningDiscovery?.reason ?? "这份材料与「" + report.studyTitle + "」有关，但本版判断没有引用它。可与已有证据核对后再决定是否调整判断。")
                sourceList(report, indices: [index])
                StudyActions {
                    Button("核对其他材料 →") { desk.open(.materials, for: report) }.buttonStyle(RoomyButton())
                    Button("少看此类") {
                        if let id = report.inputs?.ids[index] { desk.preferences.less.insert(id) }
                        dismiss()
                    }.buttonStyle(RoomyButton())
                }
            }
        case .question:
            let deadline = desk.deadline(report).map { " · " + $0.dayWords } ?? ""
            StudyLabel(text: "未决问题" + deadline, tone: .warm)
            StudyTitle(text: report.openQuestion ?? report.studyTitle)
            let branch = report.reviews.last { $0.dismissed != true && $0.branch?.question == report.openQuestion }?.branch
            description(branch?.reason ?? report.morningSummary)
            let need = branch?.test ?? report.versions?.issues.first(where: { !$0.closed })?.objection
            if let need { StudyQuote(label: "还缺哪项证据", text: need, tone: .warm) }
            FormWords("到期仍缺少证据时，保留待核实状态。")
            StudyActions {
                if report.openQuestion != nil {
                    Button(desk.follows(report) ? "停止跟踪" : "跟踪这个问题") {
                        desk.toggleQuestion(report)
                    }.buttonStyle(StudyAction()).disabled(desk.store?.loaded != true)
                }
                Button("继续查证 →") { review(report, section: .research) }.buttonStyle(RoomyButton())
            }
            if report.openQuestion != nil {
                Button(desk.deadline(report) == nil ? "明天复核" : "取消日期复核") {
                    if desk.deadline(report) == nil {
                        desk.schedule(report, for: Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: .now)))
                    } else { desk.schedule(report, for: nil) }
                }.buttonStyle(RoomyButton()).disabled(desk.store?.loaded != true)
                FormWords("复核日和跟踪状态分别保存在本机。到期后在今天查看，不发送通知。")
            }
        case .receipt, .materials:
            materials(report)
        default: EmptyView()
        }
    }

    private func description(_ text: String) -> some View {
        Text(verbatim: text).font(.callout).foregroundStyle(Color.tone(.muted)).lineSpacing(8)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func review(_ report: ResearchArchive, section: StudyDesk.Section = .overview) {
        place.review = .study(StudyDesk(archive: report.id, section: section, detail: section == .overview ? .decisions : nil))
        place.tab = .review
    }

    @ViewBuilder private func materials(_ report: ResearchArchive) -> some View {
        let excerpts = report.excerpts ?? []
        let group = report.groupedSources.first
        let indices = group?.sorted() ?? Array(excerpts.indices)
        switch route {
        case .receipt:
            StudyLabel(text: "书架 · 已入库资料", tone: .signal)
            StudyTitle(text: group == nil ? "\(indices.count) 份研究资料" : "\(indices.count) 份资料，一组观测")
            description(group == nil ? "没有已确认的同源关系，保留各份资料。" : "这些引用指向同一组观测，核对时只计一次，各篇原文分别保留。")
            if !report.studyPending.isEmpty {
                StudyLine(label: "判断待复核", tone: .warm, title: report.studyPending.first?.chapter ?? report.studyTitle, detail: "进入复盘") { review(report) }
            }
            StudyActions {
                Button("去今天查看") { desk.path = [] }.buttonStyle(StudyAction())
                Button("查看研究资料") { desk.open(.materials, for: report) }.buttonStyle(RoomyButton())
            }
            sourceList(report, indices: indices)
            Button("收录新资料") { desk.open(.intake, for: report) }.buttonStyle(RoomyButton())
        default:
            HStack {
                Image(systemName: "magnifyingglass")
                TextField("搜索标题、原段或来源", text: $search)
            }.padding(.horizontal, 12).frame(minHeight: 46).background(Color.tone(.sheet), in: RoundedRectangle(cornerRadius: 14))
            let categories = Set(metadata.values.map(\.category)).filter { !$0.isEmpty }.sorted()
            if !categories.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 15) {
                        ForEach([""] + categories, id: \.self) { value in
                            Button { category = value } label: {
                                Text(value.isEmpty ? "全部" : value)
                                    .font(.subheadline.weight(.medium)).frame(minWidth: 44, minHeight: 44)
                                    .foregroundStyle(Color.tone(category == value ? .accent : .muted))
                                    .overlay(alignment: .bottom) {
                                        if category == value { Color.tone(.accent).frame(height: 2) }
                                    }
                            }.buttonStyle(.plain)
                        }
                    }
                }.overlay(alignment: .bottom) { Rule() }
            }
            HStack {
                Text(verbatim: report.studyTitle).foregroundStyle(Color.tone(.muted)).lineLimit(1)
                Spacer()
                Button("研究主题 →") { review(report, section: .materials) }.buttonStyle(RoomyButton())
            }.font(.footnote)
            let filtered = excerpts.indices.filter { i in
                let item = source(report, at: i)
                guard category.isEmpty || item?.category == category else { return false }
                return search.isEmpty || item?.source.localizedCaseInsensitiveContains(search) == true ||
                excerpts[i].title.localizedCaseInsensitiveContains(search) ||
                excerpts[i].paragraphs.contains { $0.localizedCaseInsensitiveContains(search) }
            }
            if filtered.isEmpty { FormWords("没有找到匹配的研究资料。") }
            sourceList(report, indices: filtered)
        }
    }

    private func source(_ report: ResearchArchive, at index: Int) -> Episodes.StudySource? {
        guard let ids = report.inputs?.ids, ids.indices.contains(index),
              let excerpts = report.excerpts, excerpts.indices.contains(index),
              let item = metadata[ids[index]], item.revision == excerpts[index].revision,
              item.title == excerpts[index].title else { return nil }
        return item
    }

    private func sourceList(_ report: ResearchArchive, indices: [Int]) -> some View {
        let excerpts = report.excerpts ?? []
        let grouped = report.groupedSources
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(indices, id: \.self) { i in
                if excerpts.indices.contains(i) {
                    let anchor = report.evidence?.anchors.first { $0.source == i + 1 }
                    let shared = grouped.contains { $0.contains(i) }
                    let label = anchor.map { (shared ? "同组观测" : "引用依据") + " · E\($0.evidence)" } ?? "背景材料"
                    let item = source(report, at: i)
                    let type = route == .materials ? item?.category ?? label : label
                    let byline = [type, item?.source ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
                    StudyLine(label: byline, title: excerpts[i].title, detail: report.morningQuote(i) ?? "原段待核对") {
                        locating = i
                    }.disabled(locating != nil)
                }
            }
        }
    }
}

/// Render a two-part comparison only when the report contains a complete
/// Markdown table with explicit, consistent totals. Never infer numbers from prose.
private struct MorningComparison: View {
    private var blue: Color { .sparkPair(0x2867BF, 0x88B5EF) }
    private var amber: Color { .sparkPair(0xE7C588, 0xD0AB6B) }
    let labels: [String]
    let rows: [[String]]
    let totals: [Double]
    let first: [Double]

    init?(markdown: String) {
        let lines = markdown.components(separatedBy: .newlines)
        guard let i = lines.firstIndex(where: { $0.hasPrefix("|") }), i + 3 < lines.count,
              i + 4 == lines.count || !lines[i + 4].hasPrefix("|") else { return nil }
        let cells = lines[i...i + 3].map { line in
            line.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
        }
        guard cells.allSatisfy({ $0.count == 4 }), cells[1].allSatisfy({ $0.contains("---") }),
              cells[0][3].contains("总计") || cells[0][3].contains("合计") else { return nil }
        let values = cells.suffix(2).map { $0.dropFirst().compactMap { Double($0) } }
        guard values.allSatisfy({ $0.count == 3 && $0.allSatisfy { $0.isFinite && $0 > 0 } &&
            abs($0[0] + $0[1] - $0[2]) < 0.00001 }) else { return nil }
        labels = cells[0]
        rows = Array(cells.suffix(2))
        totals = values.map { $0[2] }
        first = values.map { $0[0] }
    }

    var body: some View {
        VStack(spacing: 11) {
            Rule()
            HStack {
                Text(labels[3]).fontWeight(.medium)
                Spacer()
                legend(labels[1], blue)
                legend(labels[2], amber)
            }
            ForEach(rows.indices, id: \.self) { i in
                HStack(spacing: 7) {
                    Text(rows[i][0]).frame(width: 44, alignment: .leading)
                    GeometryReader { size in
                        let unit = size.size.width / CGFloat(max(totals[0], totals[1]))
                        HStack(spacing: 2) {
                            bar(rows[i][1], blue, .sparkPair(0xFFFFFF, 0x101E36), first[i] * unit)
                            bar(rows[i][2], amber, .sparkPair(0x432C04, 0x291F0A), (totals[i] - first[i]) * unit)
                        }
                    }.frame(height: 30)
                    let suffix = labels[3].contains("小时") ? " 小时" : ""
                    Text(rows[i][3] + suffix).monospacedDigit().frame(minWidth: 38)
                }.accessibilityElement(children: .combine)
            }
            Rule()
        }.font(.footnote)
    }
    private func legend(_ name: String, _ color: Color) -> some View {
        HStack(spacing: 4) { RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 8, height: 8); Text(name) }
    }
    private func bar(_ text: String, _ color: Color, _ ink: Color, _ width: CGFloat) -> some View {
        Text(text).foregroundStyle(ink).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            .frame(width: max(0, width - 1), height: 30).background(color, in: RoundedRectangle(cornerRadius: 4))
            .clipped()
    }
}
