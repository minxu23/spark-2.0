import SparkCore
import SparkMobile
import SwiftUI

extension Review.Kind {
    var name: String {
        switch self {
        case .reading: "阅读复盘"
        case .clips: "剪藏复盘"
        case .topic: "来龙去脉"
        case .claims: "观点检验"
        case .picked: "综合小结"
        case .tag: "主题综述"
        }
    }
    var about: String {
        switch self {
        case .reading: "一段时间的阅读与收获"
        case .clips: "剪藏文章的内容归纳"
        case .topic: "主题的演变过程"
        case .claims: "对过往判断的检验"
        case .picked: "几篇文章说的有什么异同"
        case .tag: "一个标签下的内容合起来讲了什么"
        }
    }
    var icon: String {
        switch self {
        case .reading: "clock"
        case .clips: "bookmark"
        case .topic: "text.alignleft"
        case .claims: "checkmark"
        case .picked: "doc.on.doc"
        case .tag: "tag"
        }
    }
}

extension Review.Kind {
    /// Whether a report is of this kind, as far as its title and first words say.
    func wrote(_ report: ShelfItem) -> Bool {
        switch self {
        case .reading: report.title.hasPrefix("阅读复盘")
        case .clips: report.title.hasPrefix("剪藏复盘")
        // Spark 2.0 on the Mac wrote 「X的来龙去脉」 for a while.
        case .topic: report.title.hasPrefix("来龙去脉") || report.title.hasPrefix("主题来龙去脉") || report.title.hasSuffix("的来龙去脉")
        // The model names these, and every one begins with the same words.
        case .claims: report.title.hasPrefix("观点检验") || report.summary?.hasPrefix("本检验取") == true
        case .picked, .tag: false
        }
    }
}

/// What a sheet for a report begins with.
struct ReviewWish: Identifiable {
    let kind: Review.Kind
    var articles = [String]()
    /// The tag that a report is wanted about.
    var topic = ""
    var id: String { kind.rawValue }
}

/// Asks for the span or the topic, and says how many articles go to which model before anything is sent.
/// A sheet over articles that were chosen, or a page of 「复盘报告」 with the earlier reports of its kind below.
struct ReviewSheet: View {
    let wish: ReviewWish
    let episodes: Episodes
    /// All reports, of which the page lists those of its kind. Nil for a sheet.
    var history: ShelfList?
    var reader: (ShelfItem) -> ReaderPage? = { _ in nil }
    var begun: () -> Void = {}
    @State private var days = 7
    @State private var topic = ""
    @State private var months = 6
    @State private var opened: ReaderPage?
    @State private var outlook: Review.Outlook?
    /// What the outlook was made for.
    @State private var counted: [Int]?
    @State private var choosing = false
    /// The library's largest topics, to pick one of for 「来龙去脉」.
    @State private var tags = [String]()
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool

    /// All that the numbers depend on. Of the topic only whether there is one, because nobody searches before 「开始」.
    private var key: [Int] { [days, months, topic.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0 : 1] }
    private var review: Review { Review(wish.kind, days: days, topic: wish.kind == .tag ? wish.topic : topic, months: months, articles: wish.articles) }

    var body: some View {
        if let history {
            form(history).subPage().navigationDestination(item: $opened) { ReaderView(page: $0) }
        } else {
            NavigationStack {
                form(nil)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                        ToolbarItem(placement: .confirmationAction) { Button("开始", action: start).disabled(!canStart) }
                    }
            }
            .presentationDetents([.medium, .large])
        }
    }

    private var canStart: Bool { outlook != nil && counted == key && outlook?.problem == nil && episodes.assistant.choice != nil }

    /// Why 「生成报告」 cannot be pressed yet, said under it. While the articles are counted the line above says so.
    private var waits: String? {
        if canStart || counted != key { return nil }
        return outlook?.problem ?? (episodes.assistant.choice == nil ? "先选一个模型。" : nil)
    }

    private func start() {
        episodes.start(review)
        dismiss()
        begun()
    }

    private func form(_ history: ShelfList?) -> some View {
        Form {
                Section {
                    switch wish.kind {
                    case .reading: spans([7, 30])
                    case .clips: spans([30, 90])
                    case .topic, .claims:
                        if wish.kind == .topic, !tags.isEmpty { Chips(choices: tags.map { ($0, $0) }, chosen: [topic]) { topic = $0; focused = false } }
                        TextField(wish.kind == .claims ? "主题，可以不填" : "主题，比如：具身智能", text: $topic).focused($focused).submitLabel(.done)
                        if wish.kind == .claims {
                            Picker("检验多久以前的判断", selection: $months) {
                                Text("3个月以前").tag(3)
                                Text("半年以前").tag(6)
                                Text("一年以前").tag(12)
                            }
                        }
                    case .picked: LabeledContent("选了", value: "\(wish.articles.count)篇")
                    case .tag: LabeledContent("主题") { Text(verbatim: wish.topic) }
                    }
                } footer: { FormWords(explanation) }
                .listRowBackground(Color.tone(.soft))
                Section {
                    if counted != key { Text("正在清点…").foregroundStyle(Color.tone(.muted)) } else if let model = episodes.assistant.choice?.model {
                        LabeledContent("模型") { Text(verbatim: model) }
                    } else { Button("先选一个模型") { choosing = true } }
                } // A sheet has no 「生成报告」 below, so the reason stands here.
                footer: { if let words = cost ?? (history == nil ? waits : nil) { FormWords(words) } }
                .listRowBackground(Color.tone(.soft))
            if let history {
                Section {
                    Button("生成报告", action: start).buttonStyle(GenerateButton()).disabled(!canStart)
                        .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                } footer: { if let words = waits { FormWords(words) } }
                let mine = history.items.filter { wish.kind.wrote($0) }
                if !mine.isEmpty || history.hasMore {
                    Section("历史报告") {
                        ForEach(mine, id: \.key) { item in Button { opened = reader(item) } label: { PlainRow(item.title, Date(timeIntervalSince1970: Double(item.updated)).dayWords) }.buttonStyle(.plain) }
                        // The list of all reports comes a part at a time.
                        if history.problem != nil { Button("没有读全，重试") { Task { await history.reload() } } } else if history.hasMore {
                            ProgressView().frame(maxWidth: .infinity).id(history.items.count).onAppear { Task { await history.loadMore() } }
                        }
                    }
                    .listRowBackground(Color.tone(.soft))
                }
            }
        }
        .foregroundStyle(Color.tone(.ink))
        .formPage(appearance.palette)
        .smallTitle(wish.kind.name)
        .task(id: key) {
            let key = key, new = await episodes.outlook(review)
            if !Task.isCancelled { (outlook, counted) = (new, key) }
        }
        .task {
            // Only the first time: a topic that was cleared stays cleared when the page is come back to.
            guard wish.kind == .topic, tags.isEmpty else { return }
            tags = await episodes.topics()?.all.prefix(8).map(\.name) ?? []
            if topic.isEmpty, let first = tags.first { topic = first }
            // With nothing to pick from, the topic has to be typed.
            if tags.isEmpty, history != nil, topic.isEmpty { focused = true }
        }
        .onAppear {
            if wish.kind == .clips, days == 7 { days = 30 }
            // A page that is come back to keeps the keyboard down.
            focused = history == nil && wish.kind == .topic && topic.isEmpty && tags.isEmpty
        }
        .sheet(isPresented: $choosing) { ModelSheet(assistant: episodes.assistant) {} }
    }

    private func spans(_ all: [Int]) -> some View {
        Picker("看多长时间", selection: $days) { ForEach(all, id: \.self) { Text("近\($0)天").tag($0) } }.pickerStyle(.segmented)
    }

    private var explanation: String {
        switch wish.kind {
        case .reading: "读了什么、主要收获、反复出现的话题。\(Review.whatIsRead)"
        case .clips: "存下来的文章归成几个话题、各自要点、关注点怎么变的。"
        case .topic: "按主题检索资料库，按时间排开写。"
        case .claims: "从写过小结的内容里摘出当时的判断，对照后来的内容。不填主题，就检验那段时间以前的全部判断。每次最多用较早的\(Review.mostOld)篇和之后的\(Review.mostNew)篇，都从最近的取起。"
        case .tag: "把带这个标签的文章放在一起：合起来在讲什么、互相印证和有分歧的地方。"
        case .picked: "写出这几篇共同的话题、各自的要点和分歧。"
        }
    }

    private var cost: String? {
        guard counted == key, let outlook, outlook.problem == nil, let model = episodes.assistant.choice?.model else { return nil }
        let what = switch wish.kind {
        case .reading, .clips: (outlook.all > outlook.articles ? "一共\(outlook.all)篇，用最近的\(outlook.articles)篇。" : "") + "会把这\(outlook.articles)篇的标题、小结或开头，还有这些文章的标签（包括从服务同步来的）、你的读后感、划线和笔记（每篇最多12处）发给 \(model)，问1次。" + (wish.kind == .clips ? "也会用到更早的剪藏各标签的篇数，和同一段时间里最多20篇相关文章的标题和一句话。" : "")
        case .tag: (outlook.all > outlook.articles ? "一共\(outlook.all)篇，用最近的\(outlook.articles)篇。" : "") + "会把这个标签的名称，和这\(outlook.articles)篇的标题、小结或开头发给 \(model)，问1次。"
        case .picked: "会把这\(outlook.articles)篇的正文，还有你的读后感、划线和笔记（每篇最多12处）发给 \(model)，问1次。太长的只取前面一部分。" + (outlook.articles < wish.articles.count ? "其余的没有正文，或者是报告、简报，不用。" : "")
        case .topic: "在\(outlook.articles)篇里检索。先把提到这个主题的几段文字发给 \(model) 弄清含义，再请它判断最多\(Review.mostScreened)篇的标题和片段是否相关，最后用最多 \(Review.mostOnTopic) 篇的小结或开头写。最多问\(outlook.questions)次。"
        case .claims: topic.trimmingCharacters(in: .whitespaces).isEmpty ? "会把\(outlook.articles)篇的小结发给 \(model)，最多问\(outlook.questions)次。"
            : "在\(outlook.articles)篇里检索。先把提到这个主题的几段文字发给 \(model) 弄清含义，再请它判断最多\(Review.mostScreened)篇的标题和片段是否相关，最后用找到的小结写。最多问\(outlook.questions)次。"
        }
        return what + "可能产生费用。"
    }
}

/// White words on the accent, dark words on the lighter accent of the dark. Switched off, the same colours at 40%.
private struct GenerateButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 44)
            .foregroundStyle(Color.tone(.paper))
            .background(Color.tone(.accent), in: Capsule())
            .contentShape(Capsule())
            .opacity(enabled ? (configuration.isPressed ? 0.6 : 1) : 0.4)
    }
}

/// A report that is being written, or that failed.
struct ReviewJobRow: View {
    let job: Episodes.Job
    let episodes: Episodes

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(verbatim: job.title).font(.rowTitle).foregroundStyle(Color.tone(.ink))
            HStack(spacing: 8) {
                if job.state == .running { ProgressView().controlSize(.small) }
                Text(simplified: job.words).font(.meta).foregroundStyle(Color.tone(job.state == .failed ? .warm : .muted)).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 18) {
                // This one keeps its place, or the second of two quick taps on the other would throw the work away.
                Button(job.isOpen ? "停止" : "移除") { episodes.remove(job.id) }
                if job.state == .waiting, episodes.halt == nil || episodes.isFull, !episodes.isWorking { Button("继续", action: episodes.resume) }
                if job.state == .failed { Button("重试") { episodes.retry(job.id) } }
            }
            .buttonStyle(RoomyButton()).font(.callout)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
