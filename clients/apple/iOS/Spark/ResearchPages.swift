import SparkCore
import SparkMobile
import SwiftUI

/// A page of research, on top of the list of projects.
nonisolated enum ResearchSpot: Hashable {
    case project(String)
    case judgement(project: String, id: String)
    /// A topic of 「最近关注」, which needs no service.
    case focus(String)
}

/// The five pages of a project.
nonisolated enum ResearchPart: CaseIterable, Hashable {
    case overview, judgements, figures, calendar, reports

    var title: String {
        switch self {
        case .overview: "概览"
        case .judgements: "判断"
        case .figures: "指标"
        case .calendar: "日历"
        case .reports: "报告"
        }
    }
}

private struct ResearchPage: View {
    let spot: ResearchSpot
    /// Opens a page on top of this one.
    let open: (ResearchSpot) -> Void
    @Environment(MobileSession.self) private var session

    var body: some View {
        let research = session.research
        switch spot {
        case .focus(let name): FocusPage(name: name)
        case .project(let id):
            if let research { ProjectPage(file: research.file(id), open: open) } else { unconnected }
        case .judgement(let project, let id):
            if let research { JudgementPage(file: research.file(project), id: id) } else { unconnected }
        }
    }

    private var unconnected: some View { List { NoResearch() }.researchPage("研究") }
}

/// 「研究项目」 under 「复盘」, or one project or judgement of it, with all that is opened from there.
///
/// Its pages are pushed on the stack of 「复盘」. A stack of its own inside a pushed page does not open at all.
struct ResearchStack: View {
    @Environment(Place.self) private var place

    var body: some View {
        Group {
            if let spot = place.studied { ResearchPage(spot: spot) { place.studies.append($0) } } else {
                ResearchProjects { place.studies.append($0) }.besidePages(.research)
            }
        }
        .pageBar()
        .modifier(NextResearchPage(depth: 0))
        .id(place.studied)
    }
}

/// Pushes the page of `place.studies` that follows the first `depth` of them.
private struct NextResearchPage: ViewModifier {
    let depth: Int
    @Environment(Place.self) private var place

    func body(content: Content) -> some View {
        content.navigationDestination(item: Binding(
            get: { place.studies.count > depth ? place.studies[depth] : nil },
            set: { if $0 == nil, place.studies.count > depth { place.studies.removeSubrange(depth...) } }
        )) { spot in
            // One page leads to the next, so its type has to end somewhere.
            AnyView(ResearchPage(spot: spot) { place.studies.append($0) }.pageBar().modifier(NextResearchPage(depth: depth + 1)))
        }
    }
}

private struct NoResearch: View {
    @Environment(MobileSession.self) private var session

    var body: some View {
        if let lack = NoResearchData.now(session) { Note(text: lack.words + "。").plainRow() }
    }
}

/// Reads a project when its page comes, and again when Spark does: rights and days may have changed meanwhile.
private struct FileReading: ViewModifier {
    let file: ResearchFile
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        content.refreshable { await file.load() }
            .task { await file.load() }
            .onChange(of: phase) { if phase == .active { Task { await file.load() } } }
    }
}

private extension View {
    func reads(_ file: ResearchFile) -> some View { modifier(FileReading(file: file)) }
    func researchPage(_ title: String) -> some View { pageList().centred().solidTop().smallTitle(title).subPage() }
}

// MARK: Rows

/// 「2026-03-01」 as people read it.
func researchDay(_ date: String) -> String {
    let parts = date.split(separator: "-").compactMap { Int($0) }
    guard parts.count == 3 else { return date }
    return (parts[0] == Calendar.current.component(.year, from: .now) ? "" : "\(parts[0])年") + "\(parts[1])月\(parts[2])日"
}

private func shortDay(_ time: Int) -> String {
    let date = Date(timeIntervalSince1970: Double(time)), calendar = Calendar.current
    if calendar.isDateInToday(date) { return "今天" }
    if calendar.isDateInYesterday(date) { return "昨天" }
    return (calendar.isDate(date, equalTo: .now, toGranularity: .year) ? "" : "\(calendar.component(.year, from: date))年") + date.dayWords
}

/// What it is and how it stands, then the words themselves.
private struct ResearchRow: View {
    let kind, state, title: String
    var about = ""
    var isWarm = false
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        // Large words need the whole width.
        let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
        VStack(alignment: .leading, spacing: 0) {
            layout {
                Text(simplified: kind).fontWeight(.semibold).foregroundStyle(Color.tone(isWarm ? .warm : .ink)).lineLimit(textSize.isAccessibilitySize ? 3 : 1)
                if !textSize.isAccessibilitySize { Spacer(minLength: 0) }
                Text(simplified: state).foregroundStyle(Color.tone(.muted)).monospacedDigit().layoutPriority(1)
            }
            .lettered(.meta)
            Text(simplified: title).lettered(.title).foregroundStyle(Color.tone(.ink)).lineLimit(6).padding(.top, 5)
            if !about.isEmpty { Text(simplified: about).lettered(.meta).foregroundStyle(Color.tone(.muted)).padding(.top, 6) }
        }
        .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    /// As a row of a list, which leads on where something can be opened.
    @ViewBuilder func leading(isLast: Bool = false, _ open: (() -> Void)?) -> some View {
        if let open { Button(action: open) { self }.buttonStyle(.plain).linedRow(isLast: isLast) } else { linedRow(isLast: isLast) }
    }
}

/// A name with what is known about it.
private struct ResearchFact: View {
    let title, words: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(simplified: title).lettered(.meta).foregroundStyle(Color.tone(.muted))
            Text(simplified: words.isEmpty ? "尚未记录" : words).foregroundStyle(Color.tone(.ink))
        }
        .frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }
}

// MARK: Pages

/// A judgement in 「待复核」: its words, how its evidence goes, where it belongs and its day.
private struct WaitingCard: View {
    let one: ResearchWaiting

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(simplified: one.statement).lettered(.cardTitle).lineLimit(2)
            CardFoot {
                if let trend = one.trend { TrendMark(trend: trend) }
                Text(simplified: one.project.name).lineLimit(1)
            } day: {
                DayMark(day: one.day, isDue: one.isDue, isToday: one.isToday)
            }
        }
        .foregroundStyle(Color.tone(.ink)).multilineTextAlignment(.leading)
        .noteBox()
        .accessibilityElement(children: .combine)
    }
}

/// A project in 「全部项目」: its name, what it asks and what it has.
private struct ProjectCard: View {
    let listed: ResearchListed

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(simplified: listed.project.name).lettered(.cardTitle).lineLimit(2)
            Text(simplified: listed.question.isEmpty ? "还没有判断" : listed.question).lettered(.excerpt).lineLimit(2).padding(.top, 6)
            CardFoot {
                if listed.fresh > 0 {
                    Text("新增\(listed.fresh.words)条证据").font(.caption2.weight(.semibold)).foregroundStyle(Color.tone(.accent))
                        .padding(.horizontal, 7).padding(.vertical, 2).background(Color.gray.opacity(0.13), in: Capsule())
                }
                if let judgements = listed.judgements, let evidence = listed.evidence { Text("\(judgements.words)个判断，\(evidence.words)条证据") }
            } day: {
                if !listed.day.isEmpty { DayMark(day: listed.day, isDue: listed.isDue, isToday: listed.isToday) }
            }
        }
        .foregroundStyle(Color.tone(.ink)).multilineTextAlignment(.leading)
        .noteBox()
        .accessibilityElement(children: .combine)
    }
}

/// The last line of a card, with its day at the right. Large words go one below the other.
private struct CardFoot<Words: View, Day: View>: View {
    @ViewBuilder let words: Words
    @ViewBuilder let day: Day
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 8))
        layout {
            words
            if !textSize.isAccessibilitySize { Spacer(minLength: 0) }
            day.layoutPriority(1)
        }
        .lettered(.fine).foregroundStyle(Color.tone(.muted)).padding(.top, 9)
    }
}

private struct TrendMark: View {
    let trend: ResearchWaiting.Trend

    var body: some View {
        HStack(spacing: 3) {
            switch trend {
            case .stronger: Image(systemName: "arrow.up.right").accessibilityHidden(true); Text("走强")
            case .weaker: Image(systemName: "arrow.down.right").accessibilityHidden(true); Text("减弱")
            case .split: Text("有分歧")
            case .steady: Text("无变化")
            case .unproven: Text("暂无证据")
            }
        }
        .fontWeight(.semibold).foregroundStyle(Color.tone(trend == .stronger ? .accent : trend == .weaker ? .warm : .muted)).lineLimit(1).fixedSize()
    }
}

/// The day of the next review, with a red dot once it has come.
private struct DayMark: View {
    let day: String
    let isDue, isToday: Bool

    var body: some View {
        HStack(spacing: 5) {
            if isDue { Circle().fill(.red).frame(width: 7, height: 7).accessibilityLabel("到期") }
            Text(isToday ? "今天" : researchDay(day)).monospacedDigit()
        }
        .fontWeight(isDue ? .semibold : .regular).foregroundStyle(Color.tone(isDue ? .ink : .muted)).lineLimit(1).fixedSize()
    }
}

/// 「研究项目」: what is to be looked at again, then all projects. Whoever shows them gives them a title, and opens what was chosen.
/// The buttons for a new project and for the search are its own.
struct ResearchProjects: View {
    let open: (ResearchSpot) -> Void
    @State private var isSearching = false
    @State private var typed = ""
    @FocusState private var typing: Bool
    @State private var adding = false
    @State private var followsOrgs = false
    @State private var showsAll = false
    /// Room for two columns.
    @State private var isWide = false
    @Environment(MobileSession.self) private var session
    @Environment(\.scenePhase) private var phase

    private nonisolated static let column: CGFloat = 440, gap: CGFloat = 20

    var body: some View {
        let research = session.research
        List {
            if typed.trimmingCharacters(in: .whitespaces).isEmpty { RecentFocusRow { open(.focus($0)) } }
            if let research { content(research) } else if let lack = NoResearchData.now(session) {
                // Nothing to look at again, and no projects: the heading stays, with why.
                Group {
                    head("全部项目", nil) {}
                    Note(text: lack.words)
                }
                .placed()
            }
        }
        .pageList().centred(widest: isWide ? 2 * Self.column + Self.gap + 2 * BlueTopMeasure.margin : BlueTopMeasure.widest).solidTop()
        .onGeometryChange(for: Bool.self) { $0.size.width >= 2 * Self.column + Self.gap } action: { isWide = $0 }
        .pageTools {
            Group {
                if research != nil { Button("搜索研究项目", image: .search) { (isSearching, typed) = (!isSearching, "") }.tint(Color.tone(.ink)) }
                Menu("添加", systemImage: "plus") {
                    if research != nil { Button("新建研究项目", systemImage: "folder.badge.plus") { adding = true } }
                    // The only way there while no institution is followed.
                    Button("跟踪的机构", systemImage: "building.columns") { followsOrgs = true }
                }
                .tint(Color.tone(.ink))
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) { if isSearching { field } }
        .overlay { if let research, research.projects == nil, research.problem == nil { ProgressView("正在读取…") } }
        .refreshable {
            await research?.load()
            await research?.loadListed()
        }
        .task(id: session.researchPlaces) { await research?.load() }
        .task(id: research?.listStamp) { await research?.loadListed() }
        // Another day may have come, which changes nothing in the list.
        .onChange(of: phase) { if phase == .active { Task { await research?.load(); await research?.loadListed() } } }
        .sheet(isPresented: $followsOrgs) { OrgSheet() }
        .sheet(isPresented: $adding) { if let research { NewProjectForm(research: research) { open(.project($0)) } } }
        // It belongs to the service that was left.
        .onChange(of: session.connection?.id) { (adding, isSearching, typed, showsAll) = (false, false, "", false) }
    }

    @ViewBuilder private func content(_ research: Research) -> some View {
        let words = typed.trimmingCharacters(in: .whitespaces)
        if let problem = research.listProblem {
            Note(text: problem, action: ("重试", { Task { await research.load(); await research.loadListed() } })).plainRow()
        }
        if research.projects != nil {
            // A search shows projects only, over the whole width.
            if isWide, words.isEmpty {
                HStack(alignment: .top, spacing: Self.gap) {
                    VStack(alignment: .leading, spacing: 10) { waiting(research) }.frame(maxWidth: .infinity)
                    VStack(alignment: .leading, spacing: 10) { projects(research, words) }.frame(maxWidth: .infinity)
                }
                .placed()
            } else {
                Group {
                    if words.isEmpty { waiting(research) }
                    projects(research, words)
                }
                .placed()
            }
        }
    }

    @ViewBuilder private func waiting(_ research: Research) -> some View {
        let all = research.waiting
        // More may come while the projects are read.
        head("待复核", research.isReadingList ? nil : "\(all.count.words)条") {
            if all.count > 3 {
                Button { showsAll.toggle() } label: {
                    HStack(spacing: 4) {
                        Text(showsAll ? "收起" : "全部")
                        Image(systemName: showsAll ? "chevron.up" : "chevron.down").imageScale(.small).accessibilityHidden(true)
                    }
                    .lettered(.action).foregroundStyle(Color.tone(.accent)).frame(minWidth: 44, minHeight: 44, alignment: .trailing).contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
        ForEach(showsAll ? all : Array(all.prefix(3))) { one in
            Button { open(.judgement(project: one.project.id, id: one.thesis)) } label: { WaitingCard(one: one) }.buttonStyle(.plain)
        }
        if all.isEmpty, !research.isReadingList { Note(text: "写下假设后，到期会列在这里") }
    }

    @ViewBuilder private func projects(_ research: Research, _ words: String) -> some View {
        let shown = research.listed.filter { words.isEmpty || $0.project.name.localizedStandardContains(words) || $0.project.topic.localizedStandardContains(words) }
        head("全部项目", "\(shown.count.words)个") {}
        ForEach(shown) { listed in
            Button { open(.project(listed.project.id)) } label: { ProjectCard(listed: listed) }.buttonStyle(.plain)
        }
        if shown.isEmpty { Note(text: words.isEmpty ? "暂无项目。" : "没找到「\(words)」") }
    }

    private func head(_ title: String, _ count: String?, @ViewBuilder trailing: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title).lettered(.listName).foregroundStyle(Color.tone(.ink)).accessibilityAddTraits(.isHeader)
            if let count { Text(count).lettered(.byline).foregroundStyle(Color.tone(.muted)) }
            Spacer(minLength: 0)
            trailing()
        }
        .frame(minHeight: 44).padding(.top, 8)
    }

    private var field: some View {
        HStack(spacing: 10) {
            Image(.search).accessibilityHidden(true)
            TextField("搜索研究项目", text: $typed).focused($typing).autocorrectionDisabled().textInputAutocapitalization(.never)
                .foregroundStyle(Color.tone(.ink)).frame(minHeight: 44)
            if !typed.isEmpty {
                Button("清空", systemImage: "xmark.circle.fill") { typed = ""; typing = true }.labelStyle(.iconOnly).buttonStyle(.plain).frame(minWidth: 44, minHeight: 44).contentShape(.rect)
            }
        }
        .foregroundStyle(Color.tone(.muted))
        .padding(.horizontal, 16).frame(minHeight: 46).background(Color.tone(.side), in: RoundedRectangle(cornerRadius: 23, style: .continuous))
        .padding(.horizontal, 21).padding(.vertical, 6).background(Color.tone(.paper))
        // It has to be on the screen first.
        .onAppear { typing = true }
    }
}

private extension View {
    /// As a row of the page of all projects, on the page itself.
    func placed() -> some View {
        listRowInsets(EdgeInsets(top: 5, leading: BlueTopMeasure.margin, bottom: 5, trailing: BlueTopMeasure.margin))
            .listRowSeparator(.hidden).listRowBackground(PageRowGround()).selectionDisabled()
    }
}

/// What lies over a page of a project.
private enum ResearchSheet: Identifiable {
    case add(ResearchRecordForm.Kind), figure, review(InvestmentRecord), close(InvestmentRecord), text(String, InvestmentValue?)

    var id: String {
        switch self {
        case .add(let kind): kind.title
        case .figure: "figure"
        case .review(let one): "review " + one.id
        case .close(let one): "close " + one.id
        case .text(let id, _): "text " + id
        }
    }
}

private extension View {
    func opens(_ sheet: Binding<ResearchSheet?>, of file: ResearchFile) -> some View {
        self.sheet(item: sheet) { one in
            switch one {
            case .add(let kind): ResearchRecordForm(file: file, kind: kind)
            case .figure: FigureForm(file: file)
            case .review(let thesis): ReviewForm(file: file, thesis: thesis)
            case .close(let task): CloseTaskForm(file: file, task: task)
            case .text(let material, let position): MaterialView(file: file, material: material, position: position)
            }
        }
    }
}

/// Says why a project does not show, or that it is on its way.
private struct FileState: View {
    let file: ResearchFile

    var body: some View {
        if let problem = file.problem {
            Note(text: problem, action: file.isGone ? nil : ("重试", { Task { await file.load() } })).plainRow()
        } else if file.contents == nil {
            ProgressView("正在读取…").frame(maxWidth: .infinity).padding(.top, 40).plainRow()
        }
    }
}

/// One of the five pages of a project.
private struct ProjectPage: View {
    let file: ResearchFile
    /// Opens a page on top of this one.
    let open: (ResearchSpot) -> Void
    @Environment(Place.self) private var place
    @State private var sheet: ResearchSheet?
    /// The figures of which all periods show.
    @State private var unfolded = Set<String>()

    private var part: ResearchPart { place.parts[file.id] ?? .overview }

    private func show(_ thesis: String) { open(.judgement(project: file.id, id: thesis)) }

    var body: some View {
        List {
            FileState(file: file)
            if let contents = file.contents {
                VStack(alignment: .leading, spacing: 4) {
                    Text(simplified: contents.project.name).lettered(.section).foregroundStyle(Color.tone(.ink)).accessibilityAddTraits(.isHeader)
                    Text(simplified: contents.project.topic + (contents.project.isOpen ? "" : "，只能查看")).lettered(.meta).foregroundStyle(Color.tone(.muted))
                }
                .plainRow()
                switch part {
                case .overview: overview(contents)
                case .judgements: ForEach(contents.judgements) { row($0, contents, isLast: $0.id == contents.judgements.last?.id) }
                case .figures: ForEach(contents.figures) { figure($0, contents).linedRow(isLast: $0.id == contents.figures.last?.id) }
                case .calendar: ForEach(contents.days) { day($0, isLast: $0.id == contents.days.last?.id) }
                case .reports: ForEach(contents.reports) { report($0, contents, isLast: $0.id == contents.reports.last?.id) }
                }
                if isEmpty(contents) { Text("尚未记录").foregroundStyle(Color.tone(.muted)).plainRow() }
            }
        }
        .pageList().centred()
        .navigationTitle(part.title).navigationBarTitleDisplayMode(.inline)
        .pageMiddle { Siblings(pages: ResearchPart.allCases.map { ($0.title, $0) }, current: part) { place.parts[file.id] = $0 } }
        .pageTools {
            if let project = file.contents?.project, project.isOpen {
                Group {
                    Menu("新增", systemImage: "plus") {
                        ForEach(ResearchRecordForm.Kind.allCases) { kind in if kind != .diary || project.hasDiary { Button(kind.title) { sheet = .add(kind) } } }
                        Button("录入数值") { sheet = .figure }
                    }
                    .menuOrder(.fixed).tint(Color.tone(.ink))
                }
            }
        }
        .subPage()
        .reads(file)
        .opens($sheet, of: file)
    }

    private func isEmpty(_ contents: ResearchContents) -> Bool {
        switch part {
        case .overview: false
        case .judgements: contents.judgements.isEmpty
        case .figures: contents.figures.isEmpty
        case .calendar: contents.days.isEmpty
        case .reports: contents.reports.isEmpty
        }
    }

    @ViewBuilder private func overview(_ contents: ResearchContents) -> some View {
        ClashSection(file: file, contents: contents, clashes: contents.clashes)
        UploadSection(file: file)
        if let confirmed = contents.confirmed {
            Text("最近确认的判断").lettered(.meta).foregroundStyle(Color.tone(.muted)).plainRow()
            row(confirmed, contents)
        } else { ResearchFact(title: "最近确认的判断", words: "").linedRow() }
        ResearchFact(title: "此后的变化", words: contents.confirmed != nil && contents.news.isEmpty ? "没有变化" : contents.news.joined(separator: "，")).linedRow()
        ResearchFact(title: "下一事件", words: contents.days.first { $0.record.type == "event" && $0.date >= contents.today }.map { "\(researchDay($0.date))，\($0.title)" } ?? "").linedRow(isLast: true)
        TitledSection {
            if contents.tasks.isEmpty { Text("尚未记录").foregroundStyle(Color.tone(.muted)).plainRow() }
            ForEach(contents.tasks) { task in
                let due = task.text("due")
                Button { sheet = .close(task) } label: { PlainRow(task.text("question"), due.isEmpty ? "" : researchDay(due), tone: !due.isEmpty && due <= contents.today ? .warm : .muted) }
                    .buttonStyle(.plain).linedRow(isLast: task.id == contents.tasks.last?.id)
            }
        } header: { SectionTitle("待核实问题") }
        if contents.project.hasDiary {
            TitledSection {
                if contents.diary.isEmpty { Text("尚未记录").foregroundStyle(Color.tone(.muted)).plainRow() }
                ForEach(contents.diary) { one in
                    ResearchFact(title: "\(shortDay(one.at))，\(ResearchWords.action(one.text("action")))", words: one.text("reason")).linedRow(isLast: one.id == contents.diary.last?.id)
                }
            } header: { SectionTitle("研究日记") }
        }
    }

    private func row(_ one: InvestmentRecord, _ contents: ResearchContents, isLast: Bool = false) -> some View {
        let next = one.text("nextReview"), count = contents.proofs(of: one.id).count
        return ResearchRow(kind: ResearchWords.status(one.text("status")), state: next.isEmpty || !contents.isActive(one) ? "" : contents.isDue(one) ? "今天复核" : researchDay(next) + "复核",
                           title: one.text("statement"), about: count == 0 ? "" : "\(count)条证据").leading(isLast: isLast) { show(one.id) }
    }

    @ViewBuilder private func figure(_ figure: ResearchContents.Figure, _ contents: ResearchContents) -> some View {
        let isOpen = unfolded.contains(figure.id), hasMore = figure.values.count > 1
        let words = VStack(alignment: .leading, spacing: 6) {
            Text(simplified: figure.metric.text("name")).lettered(.title).foregroundStyle(Color.tone(.ink))
            if figure.values.isEmpty { Text("尚未记录").lettered(.meta).foregroundStyle(Color.tone(.muted)) }
            ForEach(isOpen ? figure.values : Array(figure.values.prefix(1))) { one in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(contents.period(one) + (one.data?["confirmed"]?.flag == true ? "" : "，未核对")).lettered(.meta).foregroundStyle(Color.tone(.muted))
                    Spacer(minLength: 0)
                    Text(simplified: contents.value(one)).fontWeight(.semibold).monospacedDigit().foregroundStyle(Color.tone(.ink)).multilineTextAlignment(.trailing)
                }
            }
            if hasMore, !isOpen { Text("共\(figure.values.count)期").lettered(.meta).foregroundStyle(Color.tone(.muted)) }
        }
        .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect).accessibilityElement(children: .combine)
        if hasMore { Button { unfolded.formSymmetricDifference([figure.id]) } label: { words }.buttonStyle(.plain).accessibilityHint(isOpen ? "收起" : "展开各期") } else { words }
    }

    private func day(_ day: ResearchContents.Day, isLast: Bool) -> some View {
        let open: (() -> Void)? = switch day.record.type {
        case "thesis": { show(day.record.id) }
        case "task": { sheet = .close(day.record) }
        default: nil
        }
        return ResearchRow(kind: day.kind, state: researchDay(day.date) + (day.isDue ? "，已到期" : ""), title: day.title, isWarm: false).leading(isLast: isLast, open)
    }

    private func report(_ report: InvestmentRecord, _ contents: ResearchContents, isLast: Bool) -> some View {
        let material = contents.material(report.text("material")), open: (() -> Void)? = material?.readable == true ? { sheet = .text(material!.id, nil) } : nil
        return ResearchRow(kind: "报告", state: researchDay(report.text("asOf")), title: report.text("title"), about: open == nil ? "原文不在服务上，或你无权查看" : "").leading(isLast: isLast, open)
    }
}

/// One judgement with everything for and against it.
private struct JudgementPage: View {
    let file: ResearchFile
    let id: String
    @State private var sheet: ResearchSheet?

    var body: some View {
        List {
            FileState(file: file)
            if let contents = file.contents {
                if let one = contents.record("thesis", id) { judgement(one, contents) } else { Note(text: "这条判断已被删除。").plainRow() }
            }
        }
        .researchPage("判断")
        .reads(file)
        .opens($sheet, of: file)
    }

    @ViewBuilder private func judgement(_ one: InvestmentRecord, _ contents: ResearchContents) -> some View {
        let next = one.text("nextReview"), proofs = contents.proofs(of: id), may = file.mayReview(one)
        VStack(alignment: .leading, spacing: 8) {
            Text(simplified: contents.project.name).lettered(.meta).foregroundStyle(Color.tone(.muted))
            Text(simplified: one.text("statement")).lettered(.section).foregroundStyle(Color.tone(.ink)).textSelection(.enabled).accessibilityAddTraits(.isHeader)
        }
        .frame(maxWidth: .infinity, alignment: .leading).plainRow()
        ClashSection(file: file, contents: contents, clashes: contents.clashes.filter { $0.versions.first?.key == one.key })
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(ResearchWords.status(one.text("status"))).fontWeight(.semibold).foregroundStyle(Color.tone(.ink))
                    Text("下次复核：" + (next.isEmpty || !contents.isActive(one) ? "未设定" : contents.isDue(one) ? "今天" : researchDay(next))).lettered(.meta).foregroundStyle(Color.tone(.muted))
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 0)
                if may {
                    Button { sheet = .review(one) } label: {
                        Text("复核").font(.callout.weight(.semibold)).foregroundStyle(Color.tone(.accent)).padding(.horizontal, 16).frame(minHeight: 36).background(Color.chosen, in: Capsule())
                            .frame(minHeight: 44).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
            if contents.project.isOpen, !may { Text(simplified: "由负责人或\(contents.name(one.text("owner")))复核").lettered(.meta).foregroundStyle(Color.tone(.muted)) }
        }
        .linedRow()
        ResearchFact(title: "最近确认", words: one.rev > 1 ? "\(shortDay(one.at))，\(one.text("reason"))" : "尚未确认").linedRow(isLast: true)
        TitledSection {
            if proofs.isEmpty { Text("尚未记录。阅读时选中文字，点「加入研究」。").foregroundStyle(Color.tone(.muted)).plainRow() }
            ForEach(proofs) { proof in ProofRow(file: file, proof: proof, isLast: proof.id == proofs.last?.id) { sheet = .text($0, proof.position) } }
        } header: { SectionTitle("证据", detail: "\(proofs.count)条") }
    }
}

/// Puts a project of this phone on the connected Team or Cloud, only when the person asks.
private struct UploadSection: View {
    let file: ResearchFile
    @State private var done: Int?
    @State private var problem: String?
    @State private var isAsking = false
    @State private var isSending = false

    var body: some View {
        if let name = file.uploadName {
            VStack(alignment: .leading, spacing: 4) {
                if let done {
                    Text("\(shortDay(done))已传到\(name)。以后两边各改各的，这部手机上的改动不会再传过去。").lettered(.meta).foregroundStyle(Color.tone(.muted))
                } else {
                    if let problem { Note(text: problem) }
                    Button(isSending ? "正在传…" : "传到\(name)…") { isAsking = true }
                        .buttonStyle(.borderless).foregroundStyle(Color.tone(.accent)).frame(minHeight: 44).disabled(isSending)
                }
            }
            .plainRow()
            .task(id: name) { done = await file.uploaded() }
            .confirmationDialog("把这个项目传到\(name)？", isPresented: $isAsking, titleVisibility: .visible) {
                Button("传到\(name)") {
                    isSending = true
                    Task {
                        problem = await file.upload()
                        done = await file.uploaded()
                        isSending = false
                    }
                }
            } message: {
                Text("判断、证据、待办和引用的原文会一起传上去，参与这个项目的人能读到原文。删掉和撤回的内容不传；Mac上添的条件、信号和研究对象也不传。手机上的这一份保留，之后两边不再互相同步。")
            }
        }
    }
}

/// Records that the phone and the Mac each changed. The person says which version counts.
private struct ClashSection: View {
    let file: ResearchFile
    let contents: ResearchContents
    let clashes: [ResearchContents.Clash]
    @State private var problem: String?
    @State private var isSaving = false

    var body: some View {
        if !clashes.isEmpty {
            TitledSection {
                if let problem { Note(text: problem).plainRow() }
                ForEach(clashes) { clash in
                    ForEach(Array(clash.versions.enumerated()), id: \.offset) { index, version in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(label(clash, index, version)).lettered(.meta).foregroundStyle(Color.tone(.muted))
                            Text(simplified: contents.words(of: version).joined(separator: "\n")).foregroundStyle(Color.tone(.ink))
                            Button("保留这一版") {
                                isSaving = true
                                Task {
                                    problem = await file.settle(version, of: clash)
                                    isSaving = false
                                }
                            }
                            .buttonStyle(.borderless).foregroundStyle(Color.tone(.accent)).frame(minHeight: 44).disabled(isSaving || !contents.project.isOpen)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .linedRow(isLast: index == clash.versions.count - 1)
                    }
                }
            } header: { SectionTitle("手机和Mac都改过") }
        }
    }

    private func label(_ clash: ResearchContents.Clash, _ index: Int, _ version: InvestmentRecord) -> String {
        guard let over = clash.overtaken else { return "第\(index + 1)版，\(shortDay(version.at))改的" }
        let onMac = index == 0 ? over.lostOnMac : !over.lostOnMac
        return "\(onMac ? "Mac" : "手机")上改的，\(shortDay(version.at))" + (index == 1 ? "，现在显示的" : "")
    }
}

private struct ProofRow: View {
    let file: ResearchFile
    let proof: ResearchContents.Proof
    let isLast: Bool
    let open: (String) -> Void
    /// Read once the row is on the screen.
    @State private var quote: String?

    private struct Key: Equatable {
        let evidence: String
        let rev: Int
        let readable: Bool?
    }

    var body: some View {
        let material = proof.material, isWithdrawn = material?.readable == false
        let place = [ResearchWords.place(proof.position), isWithdrawn ? "原文已撤回" : ""].filter { !$0.isEmpty }.joined(separator: "，")
        let words = material == nil ? "依据的材料你无权查看" : quote.map { $0.isEmpty ? material?.title ?? "" : $0 } ?? "…"
        ResearchRow(kind: ResearchWords.relation(proof.relation), state: shortDay(proof.link.at), title: words,
                    about: material == nil ? "" : [quote?.isEmpty == false ? material?.title ?? "" : "", place].filter { !$0.isEmpty }.joined(separator: "，"), isWarm: proof.relation == "opposes")
            .leading(isLast: isLast, material?.readable == true ? { open(proof.material?.id ?? "") } : nil)
            .task(id: Key(evidence: proof.evidence.id, rev: proof.evidence.rev, readable: material?.readable)) {
                guard material != nil else { return quote = nil }
                let found = await file.quote(proof)
                if !Task.isCancelled { quote = ResearchPassages.plain(found) }
            }
    }
}

/// The stored text of a material, at the place that was quoted.
private struct MaterialView: View {
    let file: ResearchFile
    let material: String
    let position: InvestmentValue?
    @State private var passages: ResearchPassages?
    @ScaledMetric(relativeTo: .body) private var textSize: CGFloat = 17
    @State private var problem: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        // It leaves the screen together with the right to read it.
                        if file.contents?.material(material)?.readable != true {
                            Note(text: file.problem ?? "原文已撤回，或你无权查看。")
                        } else if let passages {
                            Text(simplified: passages.title).font(.pageTitle).padding(.bottom, 12).accessibilityAddTraits(.isHeader)
                            ForEach(passages.parts.indices, id: \.self) { index in
                                let isQuoted = passages.quoted?.contains(index) == true
                                Text(simplified: passages.parts[index]).font(.passage(textSize)).lineSpacing(7).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.vertical, 8).background(isQuoted ? Color.tone(.mark) : .clear).accessibilityHint(isQuoted ? "引用的段落" : "")
                            }
                        } else if let problem { Note(text: problem) } else { ProgressView("正在读取…").frame(maxWidth: .infinity).padding(.top, 60) }
                    }
                    .scrollTargetLayout()
                    .foregroundStyle(Color.tone(.ink))
                    .frame(maxWidth: 666, alignment: .leading).padding(21).frame(maxWidth: .infinity)
                }
                .task {
                    let answer = await file.text(material)
                    problem = answer.problem
                    guard let text = answer.text else { return }
                    let found = await Task.detached { [position] in ResearchPassages(text, at: position) }.value
                    passages = found
                    guard let first = found.quoted?.lowerBound else { return }
                    // Once it is laid out.
                    try? await Task.sleep(for: .milliseconds(80))
                    scroll.scrollTo(first, anchor: .center)
                }
            }
            .onChange(of: file.contents?.material(material)?.readable) { if $1 != true { passages = nil } }
            .background(Color.tone(.paper))
            .smallTitle("原文")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
        }
    }
}
