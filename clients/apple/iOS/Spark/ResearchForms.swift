import SparkCore
import SparkMobile
import SwiftUI

/// A change that is on its way. It goes on when its form closes, and then says elsewhere what went wrong.
@Observable private final class ResearchSaving {
    var isBusy = false
    var problem: String?
    @ObservationIgnored var isShown = true

    func run(_ session: MobileSession, _ change: @escaping () async -> String?, done: @escaping () -> Void) {
        guard !isBusy else { return }
        (isBusy, problem) = (true, nil)
        Task {
            let answer = await change()
            (isBusy, problem) = (false, answer)
            if isShown { if answer == nil { done() } } else if let answer { session.unfinished = "没有保存。" + answer }
        }
    }
}

/// The frame of everything that is written for a research project. What is typed stays in memory only.
private struct ResearchForm<Fields: View>: View {
    let title: String
    var action: String? = "保存"
    /// Words that closing would lose.
    let isTyped: Bool
    var canSave = true
    /// Returns what went wrong.
    var save: () async -> String? = { nil }
    var done: () -> Void = {}
    @ViewBuilder let fields: Fields
    @State private var saving = ResearchSaving()
    @State private var leaving = false
    @Environment(\.dismiss) private var dismiss
    @Environment(MobileSession.self) private var session

    var body: some View {
        NavigationStack {
            Form {
                fields.listRowBackground(Color.tone(.soft))
                if let action {
                    Section {
                        if let problem = saving.problem { Text(simplified: problem).foregroundStyle(Color.tone(.warm)).fixedSize(horizontal: false, vertical: true) }
                        Button(saving.isBusy ? "正在保存…" : action) { saving.run(session, save) { done(); dismiss() } }
                            .buttonStyle(PrimaryButton()).disabled(!canSave || saving.isBusy)
                    }
                    .listRowBackground(Color.clear).listRowInsets(EdgeInsets()).listRowSeparator(.hidden)
                }
            }
            .foregroundStyle(Color.tone(.ink))
            // A sheet that opens from a list would take over its sections, which stand without gaps.
            .listSectionSpacing(.default)
            .scrollDismissesKeyboard(.interactively)
            .formPage(appearance.palette)
            .smallTitle(title)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(action == nil ? "关闭" : "取消") { if isTyped, !saving.isBusy { leaving = true } else { dismiss() } }
                        .confirmationDialog("放弃写好的内容？", isPresented: $leaving, titleVisibility: .visible) { Button("放弃", role: .destructive) { dismiss() } }
                }
            }
        }
        .interactiveDismissDisabled(isTyped || saving.isBusy)
        .onAppear { saving.isShown = true }
        .onDisappear { saving.isShown = false }
        // It belongs to a project of the service that was left.
        .onChange(of: session.connection?.id) { dismiss() }
    }
}

/// Choices that take as many lines as they need.
private struct ResearchChoices: View {
    let title: String
    let all: [ResearchChoice]
    @Binding var chosen: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(simplified: title).lettered(.meta).foregroundStyle(Color.tone(.muted))
            Lines(spacing: 8) {
                ForEach(all) { choice in
                    let on = choice.id == chosen
                    Button { chosen = choice.id } label: {
                        Text(simplified: choice.name).font(.subheadline.weight(on ? .semibold : .regular)).foregroundStyle(Color.tone(on ? .accent : .ink))
                            .padding(.horizontal, 14).padding(.vertical, 6).frame(minWidth: 44, minHeight: 36)
                            .background(on ? Color.chosen : .clear, in: Capsule())
                            .overlay { if !on { Capsule().strokeBorder(Color.tone(.rule), lineWidth: 1) } }
                            .frame(minHeight: 44).contentShape(.rect)
                    }
                    .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
        .accessibilityElement(children: .contain).accessibilityLabel(title)
    }
}

/// Puts views beside each other, and the next one below when the line is full.
private struct Lines: Layout {
    let spacing: CGFloat

    private func places(_ width: CGFloat, _ subviews: Subviews) -> (places: [CGRect], size: CGSize) {
        var places = [CGRect](), x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(ProposedViewSize(width: width, height: nil))
            if x > 0, x + size.width > width { (x, y, line) = (0, y + line, 0) }
            places.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            (x, line, widest) = (x + size.width + spacing, max(line, size.height), max(widest, x + size.width))
        }
        return (places, CGSize(width: widest, height: y + line))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { places(proposal.width ?? .infinity, subviews).size }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, place) in zip(subviews, places(bounds.width, subviews).places) {
            view.place(at: CGPoint(x: bounds.minX + place.minX, y: bounds.minY + place.minY), proposal: ProposedViewSize(place.size))
        }
    }
}

/// Words of several lines, with a count once they get near what the service takes.
private struct ResearchField: View {
    let title: String
    let limit: Int
    @Binding var text: String

    var body: some View {
        let count = text.unicodeScalars.count
        VStack(alignment: .trailing, spacing: 4) {
            TextField(title, text: $text, axis: .vertical).lineLimit(3...12).frame(maxWidth: .infinity, alignment: .leading)
            if count > limit * 9 / 10 { Text("\(count)/\(limit)").monospacedDigit().lettered(.meta).foregroundStyle(Color.tone(count > limit ? .warm : .muted)) }
        }
    }
}

private extension String { var isBlank: Bool { !SparkText.hasVisibleText(self) } }

/// When something comes back.
private enum Later {
    static let all = [("1", "1个月后"), ("3", "3个月后"), ("6", "半年后"), ("", "不设定")].map(ResearchChoice.init)

    /// Counted from the day at the place of the project. The end of a shorter month is its last day.
    static func day(_ choice: String, after today: String) -> String? {
        guard let months = Int(choice) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let parts = today.split(separator: "-").compactMap { Int($0) }
        let from = parts.count == 3 ? calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) : Date()
        guard let from, let day = calendar.date(byAdding: .month, value: months, to: from) else { return nil }
        let then = calendar.dateComponents([.year, .month, .day], from: day)
        return String(format: "%04d-%02d-%02d", then.year!, then.month!, then.day!)
    }
}

struct NewProjectForm: View {
    let research: Research
    var made: (String) -> Void = { _ in }
    @State private var name = ""
    @State private var kind = ResearchWords.kinds[0].id
    @State private var id: String?
    /// On this phone, unless the person says otherwise.
    @State private var place = "phone"

    var body: some View {
        let places = research.places
        ResearchForm(title: "新建研究项目", action: "新建", isTyped: !name.isBlank, canSave: !name.isBlank) {
            let answer = await research.create(name: name, kind: kind, onService: places.service && place == "service")
            id = answer.id
            return answer.problem
        } done: { if let id { made(id) } } fields: {
            Section { TextField("名称", text: $name).submitLabel(.done) }
            Section { ResearchChoices(title: "类型", all: ResearchWords.kinds, chosen: $kind) }
            if places.phone, places.service {
                Section {
                    ResearchChoices(title: "保存在", all: [ResearchChoice("phone", "这部手机"), .init("service", "连接的服务")], chosen: $place)
                } footer: { FormWords(place == "phone" ? "只存在这部手机上，不会传给服务。" : "存在服务上，断开连接后手机上看不到。") }
            }
        }
    }
}

/// Status, next day and reason are kept together.
struct ReviewForm: View {
    let file: ResearchFile
    /// The version that the person looks at. A later one only takes its place after the person was told.
    @State var thesis: InvestmentRecord
    @State private var status: String
    @State private var later = "3"
    @State private var reason = ""

    init(file: ResearchFile, thesis: InvestmentRecord) {
        self.file = file
        _thesis = State(initialValue: thesis)
        _status = State(initialValue: thesis.text("status"))
    }

    var body: some View {
        let may = file.mayReview(thesis)
        ResearchForm(title: "复核", action: may ? "保存" : nil, isTyped: !reason.isBlank, canSave: !reason.isBlank) {
            let answer = await file.review(thesis, status: status, next: Later.day(later, after: file.contents?.today ?? ""), reason: reason)
            if answer == Research.conflict, let new = file.contents?.record("thesis", thesis.id) { thesis = new }
            return answer
        } fields: {
            if let contents = file.contents {
                Section { Text(simplified: thesis.text("statement")).fontWeight(.medium) } footer: {
                    if thesis.rev > 1, !thesis.text("reason").isEmpty { FormWords("上次确认：" + thesis.text("reason")) }
                }
                if may {
                    Section {
                        ResearchChoices(title: "状态，目前为\(ResearchWords.status(thesis.text("status")))", all: ResearchWords.statuses, chosen: $status)
                        if !ResearchWords.isSettled(status) { ResearchChoices(title: "下次复核", all: Later.all, chosen: $later) }
                        ResearchField(title: "理由", limit: 2000, text: $reason)
                    }
                } else { Section { Text(simplified: contents.project.isOpen ? "只有项目负责人或这一项的责任人可以修改。" : "只能查看。") } }
            } else { Section { Text(simplified: file.problem ?? "这个项目不可用。") } }
        }
    }
}

struct CloseTaskForm: View {
    let file: ResearchFile
    @State var task: InvestmentRecord
    @State private var result = ""

    var body: some View {
        let may = file.mayClose(task)
        ResearchForm(title: "待办", action: may ? "完成" : nil, isTyped: !result.isBlank, canSave: !result.isBlank) {
            let answer = await file.closeTask(task, result: result)
            if answer == Research.conflict, let new = file.contents?.record("task", task.id) { task = new }
            return answer
        } fields: {
            if let contents = file.contents {
                Section {
                    Text(simplified: task.text("question")).fontWeight(.medium)
                    if !task.text("evidence").isEmpty { LabeledContent("需要的证据") { Text(simplified: task.text("evidence")) } }
                    LabeledContent("责任人") { Text(simplified: contents.name(task.text("owner"))) }
                    if !task.text("due").isEmpty { LabeledContent("期限", value: researchDay(task.text("due"))) }
                } footer: {
                    if contents.project.isOpen, !may { FormWords("这是阻断待办，只有项目负责人或责任人可以关闭。") }
                }
                if task.text("state") == "closed" { Section { Text("这条待办已关闭。") } } else if may { Section { ResearchField(title: "处理结果", limit: 2000, text: $result) } }
            } else { Section { Text(simplified: file.problem ?? "这个项目不可用。") } }
        }
    }
}

/// A new judgement, a new question or an entry in the diary.
struct ResearchRecordForm: View {
    enum Kind: CaseIterable, Identifiable {
        case judgement, task, diary

        var id: Self { self }
        var title: String {
            switch self {
            case .judgement: "新增判断"
            case .task: "新增待办"
            case .diary: "写研究日记"
            }
        }
    }

    let file: ResearchFile
    let kind: Kind
    let added: () -> Void
    @State private var words = ""
    @State private var later: String
    @State private var action = ""

    init(file: ResearchFile, kind: Kind, added: @escaping () -> Void = {}) {
        (self.file, self.kind, self.added) = (file, kind, added)
        _later = State(initialValue: kind == .task ? "" : "1")
    }

    var body: some View {
        let project = file.contents?.project, chosen = action.isEmpty ? project?.actions.first?.id ?? "" : action
        ResearchForm(title: kind.title, isTyped: !words.isBlank, canSave: !words.isBlank && project?.isOpen == true) {
            let day = Later.day(later, after: file.contents?.today ?? "")
            return switch kind {
            case .judgement: await file.addJudgement(words, next: day)
            case .task: await file.addTask(words, due: day)
            case .diary: await file.addDiary(words, action: chosen)
            }
        } done: { added() } fields: {
            if let project {
                Section {
                    switch kind {
                    case .judgement:
                        ResearchField(title: "可以检验的陈述", limit: 2000, text: $words)
                        ResearchChoices(title: "下次复核", all: Later.all, chosen: $later)
                    case .task:
                        ResearchField(title: "要核实的问题", limit: 2000, text: $words)
                        ResearchChoices(title: "期限", all: Later.all, chosen: $later)
                    case .diary:
                        ResearchChoices(title: "结论", all: project.actions, chosen: Binding(get: { chosen }, set: { action = $0 }))
                        ResearchField(title: "内容", limit: 8000, text: $words)
                    }
                } footer: { if kind == .diary { FormWords("日记保存后不能修改。") } }
            } else { Section { Text(simplified: file.problem ?? "这个项目不可用。") } }
        }
    }
}

struct FigureForm: View {
    let file: ResearchFile
    /// Empty for a new one.
    @State private var metric: String
    @State private var name = ""
    @State private var unit = ""
    @State private var value = ""
    @State private var type = "quarter"
    @State private var steps = 0
    @State private var isChecked = false
    @State private var correction = ""

    init(file: ResearchFile) {
        self.file = file
        _metric = State(initialValue: file.contents?.figures.first?.id ?? "")
    }

    var body: some View {
        let contents = file.contents, chosen = contents?.record("metric", metric), period = ResearchPeriod.last(type, before: contents?.today ?? "").stepped(steps)
        let old = chosen.flatMap { contents?.figure($0, period) }
        ResearchForm(title: "录入数值", isTyped: ![name, unit, value, correction].allSatisfy(\.isBlank), canSave: !value.isBlank && contents?.project.isOpen == true) {
            var entry = ResearchFile.Entry(period: period)
            (entry.metric, entry.name, entry.unit, entry.value, entry.isChecked, entry.old, entry.correction) = (chosen, chosen == nil ? name : "", chosen == nil ? unit : "", value, isChecked, old, old == nil ? "" : correction)
            return await file.add(entry)
        } fields: {
            if let contents {
                Section {
                    if !contents.figures.isEmpty {
                        Picker("指标", selection: $metric) {
                            ForEach(contents.figures) { Text(simplified: $0.metric.text("name")).tag($0.id) }
                            Text("新指标").tag("")
                        }
                    }
                    if chosen == nil {
                        TextField("指标名称", text: $name)
                        TextField("单位，例如 % 或 亿元", text: $unit).autocorrectionDisabled().textInputAutocapitalization(.never)
                    }
                }
                Section {
                    Picker("期间", selection: $type) { ForEach(ResearchWords.periods) { Text($0.name).tag($0.id) } }.pickerStyle(.segmented)
                    Stepper(value: $steps, in: -200...20) { Text(period.title).fontWeight(.semibold).monospacedDigit() }.accessibilityValue(period.title)
                    HStack {
                        TextField("数值", text: $value).keyboardType(.numbersAndPunctuation).autocorrectionDisabled()
                        if let unit = chosen?.text("unit") { Text(simplified: unit).foregroundStyle(Color.tone(.muted)) }
                    }
                }
                if let old {
                    Section { ResearchField(title: "更正原因", limit: 2000, text: $correction) } header: { FormWords("这一期已录入\(contents.value(old))，保存后更正。").textCase(nil) }
                }
                Section { Toggle("已核对原文", isOn: $isChecked).toggleStyle(.palette) } footer: { FormWords("只有核对过的数值参与条件计算。") }
            } else { Section { Text(simplified: file.problem ?? "这个项目不可用。") } }
        }
        .onChange(of: type) { steps = 0 }
    }
}

// MARK: From an article

/// Puts words of an article for or against a judgement, and comes back to the article.
struct GatherForm: View {
    let excerpt: ResearchExcerpt
    let page: ReaderPage
    let research: Research
    let done: () -> Void
    @State private var project = ""
    @State private var thesis = ""
    @State private var relation = "supports"
    @State private var adding: Adding?

    private enum Adding: Identifiable {
        case project, judgement(ResearchFile)
        var id: String { switch self { case .project: "project"; case .judgement(let file): file.id } }
    }

    var body: some View {
        let projects = research.projects?.filter(\.isOpen)
        let file = (projects?.first { $0.id == project } ?? projects?.first).map { research.file($0.id) }
        // A project of this phone takes an article of this phone or an own one; one of a service only what the service has.
        let isOnPhone = file.map { Research.isOnPhone($0.id) } ?? (research.places.phone)
        let source = isOnPhone ? research.phoneSource(of: page) : research.source(of: page)
        let all = file?.contents.map { contents in contents.judgements.filter(contents.isActive) } ?? [], chosen = all.first { $0.id == thesis } ?? all.first
        ResearchForm(title: "加入研究", action: source != nil && chosen != nil ? "加入" : nil, isTyped: false) {
            guard let source, let file, let chosen else { return "请先选择判断。" }
            let own = isOnPhone && page.connection?.isLocal != true ? page.document : nil
            return await file.addEvidence(excerpt, from: source, own: own, for: chosen.id, relation: relation, isTold: file.contents?.isShared == true)
        } done: { done() } fields: {
            Section { Text(simplified: excerpt.words).lineLimit(8).padding(.horizontal, 4).background(Color.tone(.mark)) }
            if source == nil, projects?.isEmpty == true {
                Section { Text("只能加入属于你的文章。") }
            } else if let projects {
                if projects.isEmpty {
                    Section { Button("新建研究项目") { adding = .project } } footer: { FormWords("还没有可以加入的项目。") }
                } else if let file {
                    Section {
                        ResearchChoices(title: "项目", all: projects.map { ResearchChoice($0.id, $0.name) }, chosen: Binding(get: { file.id }, set: { (project, thesis) = ($0, "") }))
                        Button("新建研究项目", systemImage: "plus") { adding = .project }
                    }
                    if source == nil {
                        Section { Text(isOnPhone ? "只能加入属于你的文章。" : "只能加入属于你、并且已经同步到服务的文章。") }
                    } else { judgements(file, all, chosen?.id) }
                }
            } else if let problem = research.problem {
                Section { Text(simplified: problem); Button("重试") { Task { await research.load() } } }
            } else { Section { ProgressView("正在读取…") } }
        }
        .presentationDetents([.large])
        .task { await research.load() }
        .task(id: file?.id) { await file?.load() }
        .sheet(item: $adding) { one in
            switch one {
            case .project: NewProjectForm(research: research) { (project, thesis) = ($0, "") }
            // The new one is what the words are for.
            case .judgement(let file): ResearchRecordForm(file: file, kind: .judgement) { thesis = file.contents?.judgements.max { $0.seq < $1.seq }?.id ?? "" }
            }
        }
    }

    @ViewBuilder private func judgements(_ file: ResearchFile, _ all: [InvestmentRecord], _ chosen: String?) -> some View {
        if let problem = file.problem { Section { Text(simplified: problem); if !file.isGone { Button("重试") { Task { await file.load() } } } } }
        if let contents = file.contents {
            if all.isEmpty {
                Section { Button("新增判断") { adding = .judgement(file) } } footer: { FormWords("项目里还没有判断。") }
            } else {
                Section {
                    ForEach(all) { one in
                        Button { thesis = one.id } label: {
                            HStack(spacing: 12) {
                                Text(simplified: one.text("statement")).fontWeight(one.id == chosen ? .semibold : .regular).foregroundStyle(Color.tone(.ink)).multilineTextAlignment(.leading)
                                Spacer(minLength: 0)
                                if one.id == chosen { Image(systemName: "checkmark").foregroundStyle(Color.tone(.accent)).accessibilityHidden(true) }
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain).accessibilityAddTraits(one.id == chosen ? .isSelected : [])
                    }
                    Button("新增判断", systemImage: "plus") { adding = .judgement(file) }
                } header: { FormWords("判断").textCase(nil) }
                Section {
                    Picker("关系", selection: $relation) { ForEach(ResearchWords.relations) { Text($0.name).tag($0.id) } }.pickerStyle(.segmented)
                } footer: { FormWords(contents.isShared ? "加入后，项目的其他参与人可以阅读这篇文章的全文。" : Research.isOnPhone(file.id) ? "这篇文章现在的全文会存进项目。" : "服务会把这篇文章的全文存进项目。") }
            }
        } else if file.problem == nil { Section { ProgressView("正在读取…") } }
    }
}

/// Opens the form above the article, and says for a moment that it worked.
struct GathersResearch: ViewModifier {
    let page: ReaderPage
    @Bindable var marking: Marking
    @State private var isDone = false
    @Environment(MobileSession.self) private var session

    func body(content: Content) -> some View {
        content
            .onChange(of: session.research != nil && !page.isGlance, initial: true) { marking.offersResearch = $1 }
            .sheet(item: $marking.gathering) { excerpt in
                if let research = session.research { GatherForm(excerpt: excerpt, page: page, research: research) { isDone = true } }
            }
            .overlay(alignment: .bottom) {
                if isDone {
                    Text("已加入研究").font(.callout).foregroundStyle(Color.tone(.ink)).padding(.horizontal, 18).frame(minHeight: 44).floating().padding(.bottom, 12)
                        .task {
                            AccessibilityNotification.Announcement("已加入研究").post()
                            try? await Task.sleep(for: .seconds(2.5))
                            isDone = false
                        }
                }
            }
    }
}
