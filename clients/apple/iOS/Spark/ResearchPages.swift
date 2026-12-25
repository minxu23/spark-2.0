import SparkCore
import SparkMobile
import SwiftUI

/// A page of research, on top of the list of projects.
nonisolated enum ResearchSpot: Hashable {
    case project(String)
    case judgement(project: String, id: String)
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
        if let research = session.connection?.research {
            switch spot {
            case .project(let id): ProjectPage(file: research.file(id), open: open)
            case .judgement(let project, let id): JudgementPage(file: research.file(project), id: id)
            }
        } else { NoResearch().researchPage("研究") }
    }
}

/// 「研究项目」 under 「复盘」, with all that is opened from there.
struct ResearchStack: View {
    @Environment(Place.self) private var place

    var body: some View {
        @Bindable var place = place
        NavigationStack(path: $place.studies) {
            ResearchProjects { place.studies.append(.project($0)) }.besidePages(.research)
                .navigationDestination(for: ResearchSpot.self) { ResearchPage(spot: $0) { place.studies.append($0) } }
        }
    }
}

private struct NoResearch: View {
    var body: some View { List { Note(text: "连接支持研究项目的服务后可以使用。").plainRow() } }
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
    return (parts[0] == Calendar.current.component(.year, from: .now) ? "" : "\(parts[0]) 年 ") + "\(parts[1]) 月 \(parts[2]) 日"
}

private func shortDay(_ time: Int) -> String {
    let date = Date(timeIntervalSince1970: Double(time)), calendar = Calendar.current
    if calendar.isDateInToday(date) { return "今天" }
    if calendar.isDateInYesterday(date) { return "昨天" }
    return (calendar.isDate(date, equalTo: .now, toGranularity: .year) ? "" : "\(calendar.component(.year, from: date)) 年 ") + date.dayWords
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

/// 「研究」 on 「复盘」: questions to the library, the judgement that most needs a look, the other projects, and the way to a new one.
struct ResearchCard: View {
    /// Nil without a service that offers it to a phone. Then only the questions are there.
    let research: Research?
    /// Whether questions can be asked here, and how many articles they go to.
    var asks = false
    var articles: Int?
    @Environment(Place.self) private var place
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var adding = false
    /// More than these stand on the page of all projects.
    private static let most = 3

    var body: some View {
        let count = research?.projects?.count ?? 0
        TitledSection {
            VStack(alignment: .leading, spacing: 0) {
                if asks {
                    ask
                    if research != nil { line }
                }
                if let research { projects(research) }
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16).background(Color.tone(.soft), in: RoundedRectangle(cornerRadius: 18))
            .plainRow()
        } header: {
            if count == 0 { SectionTitle("研究") } else { SectionTitle("研究", action: ("全部项目 \(count)", { place.study() })) }
        }
        .sheet(isPresented: $adding) { if let research { NewProjectForm(research: research) { place.study(.project($0)) } } }
    }

    /// Looks like a field, and opens the page where the question is written.
    private var ask: some View {
        Button { place.review = .discussion } label: {
            HStack(spacing: 10) {
                Image(systemName: "bubble.left").foregroundStyle(Color.tone(.accent)).accessibilityHidden(true)
                Text(articles.map { "向 \($0.words) 篇资料提问" } ?? "提问").foregroundStyle(Color.tone(.muted)).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16).padding(.vertical, 8).frame(minHeight: 46)
            .background(Color.tone(.side), in: RoundedRectangle(cornerRadius: 23)).contentShape(.rect)
        }
        .padding(.vertical, 14).accessibilityHint("回答注明出处")
    }

    @ViewBuilder private func projects(_ research: Research) -> some View {
        // Whatever waits comes first, else the project that changed last.
        let projects = research.projects ?? [], first = research.reviews.first.flatMap { due in projects.first { $0.id == due.id } } ?? projects.first
        if let problem = research.problem {
            row { Text(simplified: problem).foregroundStyle(Color.tone(.muted)); Button("重试") { Task { await research.load() } }.foregroundStyle(Color.tone(.accent)) }
        } else if research.projects == nil {
            row { ProgressView().accessibilityLabel("正在读取") }
        }
        if let first {
            ResearchLead(project: first, file: research.file(first.id), review: research.reviews.first { $0.id == first.id })
            ForEach(projects.filter { $0.id != first.id }.prefix(Self.most)) { other in
                line
                Button { place.study(.project(other.id)) } label: { row { name(other, research) } }
            }
        }
        if !projects.isEmpty || research.problem != nil || research.projects == nil { line }
        Button { adding = true } label: {
            row { Label("新建研究项目", systemImage: "plus").fontWeight(.semibold).foregroundStyle(Color.tone(.accent)); Spacer(minLength: 0) }
        }
    }

    private var line: some View { Color.tone(.rule).frame(height: 1).accessibilityHidden(true) }

    private func row(@ViewBuilder _ words: () -> some View) -> some View {
        HStack(spacing: 12) { words() }.frame(maxWidth: .infinity, minHeight: 50, alignment: .leading).contentShape(.rect)
    }

    @ViewBuilder private func name(_ project: ResearchProject, _ research: Research) -> some View {
        let due = research.reviews.first { $0.id == project.id }?.count ?? 0
        let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
            Text(simplified: project.name).font(.callout.weight(.semibold)).foregroundStyle(Color.tone(.ink)).lineLimit(2).multilineTextAlignment(.leading)
            if !textSize.isAccessibilitySize { Spacer(minLength: 0) }
            Text(simplified: due > 0 ? "\(due) 项待复核" : project.topic).lettered(.meta).foregroundStyle(Color.tone(due > 0 ? .accent : .muted)).monospacedDigit().layoutPriority(1)
        }
        .padding(.vertical, 8)
    }
}

/// The project that comes first, with one judgement of it.
private struct ResearchLead: View {
    let project: ResearchProject
    let file: ResearchFile
    let review: Research.Review?
    @Environment(Place.self) private var place

    var body: some View {
        let contents = file.contents
        // One that is due, or the active one that changed last.
        let one = review.flatMap { contents?.record("thesis", $0.first.id) } ?? contents?.judgements.first { contents?.isActive($0) == true }
        let id = one?.id ?? review?.first.id
        Button { place.study(id.map { .judgement(project: project.id, id: $0) } ?? .project(project.id)) } label: {
            VStack(alignment: .leading, spacing: 6) {
                Text(simplified: id == nil ? project.topic : project.name).lettered(.meta).foregroundStyle(Color.tone(.muted))
                Text(simplified: one?.text("statement") ?? review?.first.label ?? project.name).lettered(.title).foregroundStyle(Color.tone(.ink)).lineLimit(4)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { proofs(one, contents); Spacer(minLength: 0); due }
                    VStack(alignment: .leading, spacing: 6) { proofs(one, contents); due }
                }
            }
            .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 14).contentShape(.rect)
            .accessibilityElement(children: .combine)
        }
        .task(id: project.updated) { await file.load() }
    }

    @ViewBuilder private func proofs(_ one: InvestmentRecord?, _ contents: ResearchContents?) -> some View {
        let all = one.flatMap { contents?.proofs(of: $0.id) } ?? [], pro = all.count { $0.relation == "supports" }, contra = all.count { $0.relation == "opposes" }
        if one != nil { Text(all.isEmpty ? "尚无证据" : "支持 \(pro)，反驳 \(contra)").lettered(.meta).foregroundStyle(Color.tone(.muted)).monospacedDigit() }
    }

    @ViewBuilder private var due: some View {
        if review != nil {
            Text("今天复核").font(.footnote.weight(.semibold)).foregroundStyle(Color.tone(.paper)).padding(.horizontal, 14).padding(.vertical, 7).background(Color.tone(.accent), in: Capsule())
        }
    }
}

// MARK: Pages

/// A project by its name, then what it is about and what waits in it.
private struct ProjectRow: View {
    let project: ResearchProject
    let due: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(simplified: project.name).lettered(.title).foregroundStyle(Color.tone(.ink)).lineLimit(3)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { topic; Spacer(minLength: 0); state }
                VStack(alignment: .leading, spacing: 2) { topic; state }
            }
            .lettered(.meta)
        }
        .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    private var topic: some View { Text(simplified: project.topic).foregroundStyle(Color.tone(.muted)) }
    private var state: some View { Text(due > 0 ? "\(due) 项待复核" : shortDay(project.updated) + "更新").foregroundStyle(Color.tone(due > 0 ? .accent : .muted)).monospacedDigit() }
}

/// All projects. Whoever shows them gives them a title, and opens the one that was chosen.
/// The buttons for a new project and for the search are its own.
struct ResearchProjects: View {
    let open: (String) -> Void
    @State private var isSearching = false
    @State private var typed = ""
    @FocusState private var typing: Bool
    @State private var adding = false
    @Environment(MobileSession.self) private var session

    var body: some View {
        Group { if let research = session.connection?.research { list(research) } else { NoResearch() } }
            .pageList().centred().solidTop()
            // It belongs to the service that was left.
            .onChange(of: session.connection?.id) { (adding, isSearching, typed) = (false, false, "") }
    }

    private func list(_ research: Research) -> some View {
        let words = typed.trimmingCharacters(in: .whitespaces)
        let shown = research.projects?.filter { words.isEmpty || $0.name.localizedStandardContains(words) || $0.topic.localizedStandardContains(words) }
        return List {
            if let problem = research.problem { Note(text: problem, action: ("重试", { Task { await research.load() } })).plainRow() }
            if let shown {
                if shown.isEmpty { Note(text: words.isEmpty ? "暂无项目。" : "没找到「\(words)」").plainRow() }
                ForEach(shown) { project in
                    Button { open(project.id) } label: { ProjectRow(project: project, due: research.reviews.first { $0.id == project.id }?.count ?? 0) }
                        .buttonStyle(.plain).linedRow(isLast: project.id == shown.last?.id)
                }
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("新建研究项目", systemImage: "plus") { adding = true }.tint(Color.tone(.ink))
                Button("搜索研究项目", image: .search) { (isSearching, typed) = (!isSearching, "") }.tint(Color.tone(.ink))
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) { if isSearching { field } }
        .overlay { if research.projects == nil, research.problem == nil { ProgressView("正在读取…") } }
        .refreshable { await research.load() }
        .task { await research.load() }
        .sheet(isPresented: $adding) { NewProjectForm(research: research) { open($0) } }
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
        .padding(.horizontal, 16).frame(minHeight: 46).background(Color.tone(.side), in: RoundedRectangle(cornerRadius: 23))
        .padding(.horizontal, 21).padding(.vertical, 6).background(Color.tone(.paper))
        // It has to be on the screen first.
        .onAppear { typing = true }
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
        .toolbar {
            ToolbarItem(placement: .principal) { Siblings(pages: ResearchPart.allCases.map { ($0.title, $0) }, current: part) { place.parts[file.id] = $0 } }
            if let project = file.contents?.project, project.isOpen {
                ToolbarItem(placement: .topBarTrailing) {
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
                           title: one.text("statement"), about: count == 0 ? "" : "\(count) 条证据").leading(isLast: isLast) { show(one.id) }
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
            if hasMore, !isOpen { Text("共 \(figure.values.count) 期").lettered(.meta).foregroundStyle(Color.tone(.muted)) }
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
        } header: { SectionTitle("证据", detail: "\(proofs.count) 条") }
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
