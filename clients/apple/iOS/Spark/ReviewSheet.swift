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
        case .reading: "这段时间读了什么、收获"
        case .clips: "存下来的文章讲了什么"
        case .topic: "一个主题怎么演变"
        case .claims: "当初的判断应验了没"
        case .picked: "几篇文章说的有什么异同"
        case .tag: "一个标签下的内容合起来讲了什么"
        }
    }
    var icon: String {
        switch self {
        case .reading: "book"
        case .clips: "bookmark"
        case .topic: "point.topleft.down.to.point.bottomright.curvepath"
        case .claims: "checkmark.seal"
        case .picked: "doc.on.doc"
        case .tag: "tag"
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
struct ReviewSheet: View {
    let wish: ReviewWish
    let episodes: Episodes
    var begun: () -> Void = {}
    @State private var days = 7
    @State private var topic = ""
    @State private var months = 6
    @State private var outlook: Review.Outlook?
    /// What the outlook was made for.
    @State private var counted: [Int]?
    @State private var choosing = false
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool

    /// All that the numbers depend on. Of the topic only whether there is one, because nobody searches before 「开始」.
    private var key: [Int] { [days, months, topic.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0 : 1] }
    private var review: Review { Review(wish.kind, days: days, topic: wish.kind == .tag ? wish.topic : topic, months: months, articles: wish.articles) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    switch wish.kind {
                    case .reading: spans([7, 30])
                    case .clips: spans([30, 90])
                    case .topic, .claims:
                        TextField(wish.kind == .claims ? "主题，可以不填" : "主题，比如：具身智能", text: $topic).focused($focused).submitLabel(.done)
                        if wish.kind == .claims {
                            Picker("检验多久以前的判断", selection: $months) {
                                Text("3 个月以前").tag(3)
                                Text("半年以前").tag(6)
                                Text("一年以前").tag(12)
                            }
                        }
                    case .picked: LabeledContent("选了", value: "\(wish.articles.count) 篇")
                    case .tag: LabeledContent("主题") { Text(verbatim: wish.topic) }
                    }
                } footer: { FormWords(explanation) }
                .listRowBackground(Color.tone(.soft))
                Section {
                    if counted != key { Text("正在清点…").foregroundStyle(Color.tone(.muted)) } else if let problem = outlook?.problem { Text(simplified: problem).foregroundStyle(Color.tone(.warm)) } else if let model = episodes.assistant.choice?.model {
                        LabeledContent("模型") { Text(verbatim: model) }
                    } else { Button("先选一个模型") { choosing = true } }
                } footer: { if let words = cost { FormWords(words) } }
                .listRowBackground(Color.tone(.soft))
            }
            .foregroundStyle(Color.tone(.ink))
            .scrollContentBackground(.hidden).background(Color.tone(.paper))
            .navigationTitle(wish.kind.name).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("开始") {
                        episodes.start(review)
                        dismiss()
                        begun()
                    }
                    .disabled(outlook == nil || counted != key || outlook?.problem != nil || episodes.assistant.choice == nil)
                }
            }
            .task(id: key) {
                let key = key, new = await episodes.outlook(review)
                if !Task.isCancelled { (outlook, counted) = (new, key) }
            }
            .onAppear {
                if wish.kind == .clips, days == 7 { days = 30 }
                focused = wish.kind == .topic
            }
            .sheet(isPresented: $choosing) { ModelSheet(assistant: episodes.assistant) {} }
        }
        .presentationDetents([.medium, .large])
    }

    private func spans(_ all: [Int]) -> some View {
        Picker("看多长时间", selection: $days) { ForEach(all, id: \.self) { Text("近 \($0) 天").tag($0) } }.pickerStyle(.segmented)
    }

    private var explanation: String {
        switch wish.kind {
        case .reading: "读了什么、主要收获、反复出现的话题。\(Review.whatIsRead)"
        case .clips: "存下来的文章归成几个话题、各自要点、关注点怎么变的。"
        case .topic: "按主题检索资料库，按时间排开写。"
        case .claims: "从写过小结的内容里摘出当时的判断，对照后来的内容。不填主题，就检验那段时间以前的全部判断。每次最多用较早的 \(Review.mostOld) 篇和之后的 \(Review.mostNew) 篇，都从最近的取起。"
        case .tag: "把带这个标签的文章放在一起：合起来在讲什么、互相印证和有分歧的地方。"
        case .picked: "写出这几篇共同的话题、各自的要点和分歧。"
        }
    }

    private var cost: String? {
        guard counted == key, let outlook, outlook.problem == nil, let model = episodes.assistant.choice?.model else { return nil }
        let what = switch wish.kind {
        case .reading, .clips: (outlook.all > outlook.articles ? "一共 \(outlook.all) 篇，用最近的 \(outlook.articles) 篇。" : "") + "会把这 \(outlook.articles) 篇的标题、小结或开头，还有这些文章的标签（包括从服务同步来的）、你的读后感、划线和笔记（每篇最多 12 处）发给 \(model)，问 1 次。" + (wish.kind == .clips ? "也会用到更早的剪藏各标签的篇数，和同一段时间里最多 20 篇相关文章的标题和一句话。" : "")
        case .tag: (outlook.all > outlook.articles ? "一共 \(outlook.all) 篇，用最近的 \(outlook.articles) 篇。" : "") + "会把这个标签的名称，和这 \(outlook.articles) 篇的标题、小结或开头发给 \(model)，问 1 次。"
        case .picked: "会把这 \(outlook.articles) 篇的正文，还有你的读后感、划线和笔记（每篇最多 12 处）发给 \(model)，问 1 次。太长的只取前面一部分。" + (outlook.articles < wish.articles.count ? "其余的没有正文，或者是报告、简报，不用。" : "")
        case .topic: "在 \(outlook.articles) 篇里检索。先把提到这个主题的几段文字发给 \(model) 弄清含义，再请它判断最多 \(Review.mostScreened) 篇的标题和片段是否相关，最后用最多 \(Review.mostOnTopic) 篇的小结或开头写。最多问 \(outlook.questions) 次。"
        case .claims: topic.trimmingCharacters(in: .whitespaces).isEmpty ? "会把 \(outlook.articles) 篇的小结发给 \(model)，最多问 \(outlook.questions) 次。"
            : "在 \(outlook.articles) 篇里检索。先把提到这个主题的几段文字发给 \(model) 弄清含义，再请它判断最多 \(Review.mostScreened) 篇的标题和片段是否相关，最后用找到的小结写。最多问 \(outlook.questions) 次。"
        }
        return what + "可能产生费用。"
    }
}

/// The ways to a report, as on the page of Spark 1.0.
struct ReviewTiles: View {
    let choose: (ReviewWish) -> Void
    let discuss: () -> Void
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        VStack(spacing: 10) {
            if size.isAccessibilitySize { tile(.reading); tile(.clips); tile(.topic); tile(.claims) } else {
                Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                    GridRow { tile(.reading); tile(.clips) }
                    GridRow { tile(.topic); tile(.claims) }
                }
            }
            Button(action: discuss) {
                HStack(spacing: 10) {
                    Image(systemName: "bubble.left.and.bubble.right").foregroundStyle(Color.tone(.accent)).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("讨论").font(.rowTitle)
                        Text("向整个资料库提问，回答注明出处").font(.meta).foregroundStyle(Color.tone(.muted))
                    }
                    Spacer(minLength: 0)
                }
                .modifier(Card())
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 6)
    }

    private func tile(_ kind: Review.Kind) -> some View {
        Button { choose(ReviewWish(kind: kind)) } label: {
            VStack(alignment: .leading, spacing: 5) {
                Image(systemName: kind.icon).foregroundStyle(Color.tone(.accent)).frame(minHeight: 22).accessibilityHidden(true)
                Text(kind.name).font(.rowTitle)
                Text(kind.about).font(.meta).foregroundStyle(Color.tone(.muted)).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxHeight: .infinity, alignment: .topLeading)
            .modifier(Card())
        }
        .buttonStyle(.plain)
    }

    private struct Card: ViewModifier {
        func body(content: Content) -> some View {
            content.foregroundStyle(Color.tone(.ink)).padding(14).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.tone(.soft), in: RoundedRectangle(cornerRadius: 12)).contentShape(.rect)
        }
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
