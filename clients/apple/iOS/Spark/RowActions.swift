import SparkCore
import SparkMobile
import SwiftUI

/// What a list does with its rows. One question for the whole list, because every row would ask its own again.
@Observable final class RowWork {
    /// Set while several rows are being chosen.
    var picked: Set<ShelfItem.Key>?
    /// Waits for the answer whether they go into the trash.
    var discarding = [ShelfItem]()
    /// Articles are on their way into the trash.
    var moving = false
    var shared: Shared?
    /// What did not work.
    var problem: String?
    /// Articles that the person wants summaries of.
    var wanted: [String]?
    /// Articles that one report is wanted about.
    var review: ReviewWish?
    /// The article whose tags the person looks at.
    var tagging: Tagging?
    private(set) var generation = UUID()

    func resetForLibraryChange() {
        generation = UUID()
        picked = nil
        discarding = []
        moving = false
        shared = nil
        problem = nil
        wanted = nil
        review = nil
        tagging = nil
    }

    struct Tagging: Identifiable {
        let id: ShelfItem.Key
    }

    struct Shared: Identifiable {
        let id = UUID()
        let item: Connection.Shared
    }

    func toggle(_ key: ShelfItem.Key) { picked?.formSymmetricDifference([key]) }

    func share(_ item: ShelfItem, of connection: Connection) {
        let started = generation
        Task {
            let found = await connection.share(item)
            guard generation == started else { return }
            if case .problem(let words) = found { problem = words } else { shared = Shared(item: found) }
        }
    }
}

/// Star, later, the trash and other apps without opening the article, as in Spark 1.0.
struct ItemActions: ViewModifier {
    let connection: Connection
    let item: ShelfItem
    var work: RowWork?
    /// Whether several rows can be chosen here and sources fold.
    var choosesMany = true
    /// Why 「推荐」 shows it.
    var reason: String?
    @Environment(Place.self) private var place

    /// Whoever takes it off by mistake may not find it again.
    private func setLater(_ on: Bool) {
        connection.set(.later, on, of: item)
        if !on { place.undo = Undo(text: "已移出稍后再读") { connection.set(.later, true, of: item) } }
    }

    func body(content: Content) -> some View {
        let starred = item.starred == true, later = item.later == true, read = item.read == true
        content
            .swipeActions(edge: .leading) {
                Button(starred ? "取消星标" : "星标", image: .star) { connection.set(.starred, !starred, of: item) }.tint(Color.tone(.swipe))
                Button(later ? "移出" : "稍后再读", image: .later) { setLater(!later) }.tint(Color.tone(.swipe))
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                if let work, connection.canArchive(item) { Button("废纸篓", systemImage: "trash") { work.discarding = [item] }.tint(.red) }
            }
            .contextMenu {
                if let reason { Section("推荐理由：\(reason)") {} }
                Button(starred ? "取消星标" : "加星标") { connection.set(.starred, !starred, of: item) }
                Button(later ? "移出稍后再读" : "稍后再读") { setLater(!later) }
                Button(read ? "标为未读" : "标为已读") { connection.set(.read, !read, of: item) }
                if let work {
                    if item.kind == .doc { Button("标签…") { work.tagging = .init(id: item.key) } }
                    Button("分享…") { work.share(item, of: connection) }
                    if choosesMany { Button("选择多篇") { work.picked = [item.key] } }
                    if connection.canArchive(item) { Button("移到废纸篓", role: .destructive) { work.discarding = [item] } }
                }
                if choosesMany, let source = item.source, !source.isEmpty { Button("把「\(source)」折成一行") { Task { await connection.setFolded(source, true) } } }
            }
    }
}

/// The questions and sheets that the rows of a list lead to, and the bar while several are chosen.
struct RowQuestions: ViewModifier {
    let connection: Connection
    @Bindable var work: RowWork
    /// The rows on the screen.
    let items: [ShelfItem]
    @Environment(Place.self) private var place
    @Environment(MobileSession.self) private var session
    @Environment(\.isPhone) private var isPhone

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .bottom, spacing: 0) { if work.picked != nil { bar } }
            .onChange(of: work.picked != nil) { tell($1) }
            .onAppear { tell(work.picked != nil) }
            .onDisappear { tell(false) }
            .confirmationDialog(work.discarding.count == 1 ? "移到废纸篓？" : "把\(work.discarding.count)篇移到废纸篓？",
                                isPresented: Binding(get: { !work.discarding.isEmpty }, set: { if !$0 { work.discarding = [] } }), titleVisibility: .visible, presenting: work.discarding) { leaving in
                Button("移到废纸篓", role: .destructive) { archive(leaving) }
            } message: { leaving in
                Text((leaving.count == 1 ? "「\(leaving[0].title)」" : "") + connection.trashWords(leaving, syncs: session.librarySync?.isOn == true))
            }
            .alert("没有完成", isPresented: Binding(get: { work.problem != nil }, set: { if !$0 { work.problem = nil } })) {} message: { Text(simplified: work.problem ?? "") }
            .sheet(item: $work.shared) { ShareSheet(item: $0.item).presentationDetents([.medium, .large]) }
            .sheet(item: $work.tagging) { if let host = connection.host($0.id) { TagSheet(connection: host, article: $0.id.there) } }
            // Nothing of a service may stay on the screen without it.
            .onChange(of: [connection.id, session.current?.id, session.connection?.id]) {
                work.resetForLibraryChange()
            }
            .modifier(SummaryQuestion(wanted: $work.wanted) { work.picked = nil })
            .sheet(item: $work.review) { wish in
                if let episodes = session.episodes {
                    ReviewSheet(wish: wish, episodes: episodes, begun: {
                        work.picked = nil
                        // An open report would hide the one that is being written.
                        (place.tab, place.review) = (.review, connection.isLocal ? .reports : nil)
                    })
                }
            }
    }

    private var chosen: [ShelfItem] { items.filter { work.picked?.contains($0.key) == true } }

    private func tell(_ picks: Bool) { if picks { place.pickers.insert(ObjectIdentifier(work)) } else { place.pickers.remove(ObjectIdentifier(work)) } }

    private var bar: some View {
        let chosen = chosen
        let count = Text(work.moving ? "正在移到废纸篓…" : work.wanted != nil ? "正在清点…" : "已选\(chosen.count)篇").monospacedDigit()
        let buttons = HStack(spacing: 18) {
            Button(chosen.count == items.count ? "全不选" : "全选") { work.picked = chosen.count == items.count ? [] : Set(items.map(\.key)) }.disabled(items.isEmpty || work.moving)
            Menu("处理") {
                Button("加星标") { mark(.starred, true) }
                Button("稍后再读") { mark(.later, true) }
                Button("标为已读") { mark(.read, true) }
                Button("标为未读") { mark(.read, false) }
                if connection.isLocal {
                    // The model of this phone reads only what lies here.
                    let here = chosen.compactMap(connection.localID), less = here.count < chosen.count ? "（手机上的\(here.count)篇）" : ""
                    if !here.isEmpty { Button("整理或写小结…" + less) { work.wanted = here } }
                    if here.count > 1 { Button("综合小结…" + less) { work.review = ReviewWish(kind: .picked, articles: here) } }
                }
                let own = chosen.filter(connection.canArchive)
                if !own.isEmpty { Button(own.count == chosen.count ? "移到废纸篓" : "把自己的\(own.count)篇移到废纸篓", role: .destructive) { work.discarding = own } }
            }
            .disabled(chosen.isEmpty || work.moving || work.wanted != nil)
            Button("取消") { (work.picked, work.wanted) = (nil, nil) }
        }
        // Large letters need two lines.
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 18) { count; Spacer(minLength: 0); buttons.fixedSize() }
            VStack(alignment: .leading, spacing: 0) { count; buttons }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(RoomyButton()).font(.callout).foregroundStyle(Color.tone(.ink))
        .padding(.horizontal, 21).padding(.vertical, 6)
        .background(Color.tone(.bar).ignoresSafeArea(edges: isPhone ? [.horizontal, .bottom] : .horizontal))
    }

    private func mark(_ flag: ReadingFlag, _ on: Bool) {
        connection.set(flag, on, of: chosen)
        work.picked = nil
    }

    private func archive(_ leaving: [ShelfItem]) {
        let picked = work.picked
        let started = work.generation
        work.moving = true
        let discarded = connection.discarding(leaving)
        Task {
            // The person may be on another page by now.
            let result = await connection.archive(leaving)
            guard work.generation == started else { return }
            if let problem = result { session.unfinished = problem } else { place.offer(discarded, of: connection, session) }
            work.moving = false
            // The person may have begun to choose others meanwhile.
            if work.picked == picked { work.picked = nil } else { work.picked?.subtract(leaving.map(\.key)) }
            for item in leaving where connection.isGone(item) { _ = place.close(item.key) }
        }
    }
}

extension Place {
    func offer(_ discarded: Connection.Discarded, of connection: Connection, _ session: MobileSession) {
        undo = Undo(text: discarded.count == 1 ? "已移到废纸篓" : "已把\(discarded.count)篇移到废纸篓") {
            Task { if let problem = await connection.putBack(discarded) { session.unfinished = "没有全部恢复。" + problem } }
        }
    }
}

extension Connection {
    /// What follows when articles go into the trash.
    func trashWords(_ items: [ShelfItem], syncs: Bool) -> String {
        let back = "可以在书架底部的废纸篓里恢复。"
        let there = isLocal ? items.filter { $0.away != nil } : items, shared = there.count { $0.shared != false }
        guard !there.isEmpty else { return (syncs ? "同步过的文章，在服务上也会移到废纸篓。" : "") + back }
        return (there.contains { $0.away == .version } ? "手机上和 \(guests?.name ?? "服务") 上的两份都会移走。" : "")
            + (isLocal && there.count < items.count ? "其中\(there.count)篇在 \(guests?.name ?? "服务") 上，移走后" : "")
            + (shared > 0 ? "所有设备上都不再显示，\(items.count > 1 && shared < items.count ? "其中\(shared)篇的" : "")共享也会停止。以后恢复，要在 Mac 或网页版重新共享。" : "所有设备上都不再显示。" + back)
    }
}

/// Says how many articles go to which model before anything is sent. Without a model it lets the person choose one first.
struct SummaryQuestion: ViewModifier {
    @Binding var wanted: [String]?
    var begun: () -> Void = {}
    @Environment(MobileSession.self) private var session
    @State private var plan: Episodes.Plan?
    @State private var plannedFor: [Connection.ID?]?
    private var scope: [Connection.ID?] { [session.current?.id, session.connection?.id] }

    private func clearPlan() {
        plannedFor = nil
        plan = nil
        asking = false
        isChosen = false
        choosing = false
    }
    @State private var asking = false
    @State private var choosing = false
    @State private var isChosen = false
    @State private var handoff: BatchRequest?
    @State private var handed: String?

    func body(content: Content) -> some View {
        content
            .task(id: wanted) {
                guard let ids = wanted, let episodes = session.episodes else { clearPlan(); return }
                let owner = scope
                let new = await episodes.plan(ids)
                guard !Task.isCancelled, wanted == ids, scope == owner else { return }
                if BatchLimit.isLarge(new.articles.count, on: batchDevice) {
                    let found = await session.batchItems(of: new.articles.map(\.id))
                    guard !Task.isCancelled, wanted == ids, scope == owner else { return }
                    handoff = BatchRequest(items: found.items, action: .process, unable: found.unable, articles: new.articles.map(\.id))
                    wanted = nil
                    return
                }
                plannedFor = owner
                plan = new
                if new.articles.isEmpty || episodes.assistant.choice != nil { asking = true } else { (isChosen, choosing) = (false, true) }
            }
            .onChange(of: scope) { clearPlan(); wanted = nil; handoff = nil }
            .batchHandoff($handoff) {
                handed = $0
                begun()
            }
            .alert("批量任务", isPresented: Binding(get: { handed != nil }, set: { if !$0 { handed = nil } })) {} message: { Text(simplified: handed ?? "") }
            .confirmationDialog(title, isPresented: $asking, titleVisibility: .visible) {
                if let plan, !plan.articles.isEmpty {
                    Button("开始") {
                        guard let owner = plannedFor, owner == scope, wanted != nil else { return }
                        Task {
                            guard owner == scope else { return }
                            await session.episodes?.start(plan.articles)
                        }
                        begun()
                    }
                }
            } message: { Text(message) }
            .onChange(of: asking) { if !$1 { wanted = nil } }
            .sheet(isPresented: $choosing) {
                // The question follows once the sheet is gone.
                if isChosen, plannedFor == scope, wanted != nil { asking = true } else { wanted = nil }
            } content: {
                if let assistant = session.episodes?.assistant {
                    NavigationStack {
                        AssistantView(assistant: assistant) { (isChosen, choosing) = (true, false) }
                            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { choosing = false } } }
                    }
                }
            }
    }

    private var title: String {
        guard let plan, !plan.articles.isEmpty else { return "没有可以整理的文章" }
        return "整理\(plan.articles.count)篇？"
    }

    private var message: String {
        guard let plan else { return "" }
        let skipped = plan.skipped.isEmpty ? "" : (plan.articles.isEmpty ? "" : "不整理的：") + plan.skipped + "。"
        guard !plan.articles.isEmpty else { return skipped }
        return "文字会一篇一篇发给 \(session.episodes?.assistant.choice?.model ?? "模型")，可能产生费用。节目写小结和整理稿，文章只写小结。" + skipped
    }
}

private struct ShareSheet: UIViewControllerRepresentable {
    let item: Connection.Shared

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let items: [Any] = switch item {
        case .page(let url): [url]
        case .text(let text): [text]
        case .problem: []
        }
        return UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// All articles of a source, or of a group that the person asked for, as one row, which opens them.
struct FoldedRow: View {
    let connection: Connection
    /// The one that stands first.
    let item: ShelfItem
    var isLast = false
    var margin: CGFloat = 21
    @Environment(Place.self) private var place
    @Environment(MobileSession.self) private var session

    private var source: String { item.source ?? "" }
    private func unfold(_ rule: FoldRule?) {
        if let rule { _ = connection.folded.remove(rule: rule.id) } else { Task { await connection.setFolded(source, false) } }
    }

    var body: some View {
        let rule = connection.foldRule(of: item)
        let tally = rule.map { connection.folded.tallies[$0.id] } ?? (connection.isLocal ? session.subscriptions?.tallies[source] : nil)
        let count = tally?.count ?? (rule != nil ? nil : connection.facets.value?.sources.first { $0.name == source }?.count)
        Button { if let rule { place.open(ShelfFilter(fold: rule.filter)) } else { place.open(source: source, category: item.category) } } label: {
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: rule?.name ?? source).lettered(.title).foregroundStyle(Color.tone(.ink))
                Text(verbatim: item.title).lettered(.summary).foregroundStyle(Color.tone(.muted)).lineLimit(1).padding(.top, 3)
                HStack(spacing: 6) {
                    Image(systemName: "square.stack.3d.up").font(.caption).foregroundStyle(Color.tone(.muted)).accessibilityHidden(true)
                    RowFacts(tally.map { $0.unread > 0 ? "\($0.unread)篇未读" : "全部已读" } ?? (rule == nil ? "来源" : "一组"), count.map { "\($0)篇" } ?? "")
                }
                .padding(.top, 6)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityElement(children: .combine).accessibilityAddTraits(.isButton).accessibilityHint(rule == nil ? "打开这个来源的全部文章" : "打开这一组的全部文章")
        .linedRow(isLast: isLast, margin: margin)
        .contextMenu { Button("不再折成一行") { unfold(rule) } }
        .swipeActions(edge: .leading) { Button("展开") { unfold(rule) }.tint(Color.tone(.swipe)) }
    }
}
