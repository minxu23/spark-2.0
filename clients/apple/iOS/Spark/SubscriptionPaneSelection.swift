import SparkCore
import SparkMobile
import SwiftUI

struct SubscriptionPaneCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.tone(.side), in: RoundedRectangle(cornerRadius: 14))
            .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(Color.tone(.rule)).allowsHitTesting(false) }
    }
}

struct SubscriptionPaneRule: View {
    var body: some View {
        Rectangle().fill(Color.tone(.rule)).frame(height: 1).accessibilityHidden(true)
    }
}

struct SubscriptionPaneTab: View {
    let title: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(verbatim: title)
                .font(.subheadline.weight(selected ? .semibold : .medium))
                .fixedSize(horizontal: true, vertical: false)
                .frame(minWidth: 44, minHeight: 44)
                .foregroundStyle(Color.tone(selected ? .accent : .muted))
                .overlay(alignment: .bottom) {
                    if selected { Capsule().fill(Color.tone(.accent)).frame(height: 2).accessibilityHidden(true) }
                }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct SubscriptionPaneTrailingIcon: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.title.font(.subheadline.weight(.medium))
            configuration.icon.font(.footnote).accessibilityHidden(true)
        }
    }
}

struct SubscriptionPaneOptionalIcon: LabelStyle {
    @Environment(\.sparkForm) private var form
    @Environment(\.dynamicTypeSize) private var size

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon
            if form == .pad, !size.isAccessibilitySize { configuration.title }
        }
        .frame(minWidth: 44, minHeight: 44)
    }
}

/// The mobile feed engine has already collected these rows. The next action is an explicit model job.
struct SubscriptionPaneSelection: View {
    let subscriptions: Subscriptions
    let connection: Connection
    let episodes: Episodes
    let sourceIDs: [Feed.ID]
    @StudyLanguage private var t
    @Environment(MobileSession.self) private var session
    @Environment(\.sparkMargin) private var margin
    @State private var sourceID: Feed.ID?
    @State private var rows = [ShelfItem]()
    @State private var selected = [String: Episodes.SubscriptionItem]()
    @State private var next: String?
    @State private var loading = true
    @State private var problem: String?
    @State private var reviewing = false
    @State private var loadedSource: Source?
    @State private var retry = 0
    @State private var seen = Set<String>()
    @State private var generation = UUID()

    private typealias Source = Episodes.SubscriptionSource

    private struct Load: Equatable {
        let source: Source?
        let retry: Int
    }

    private var feeds: [Feed] {
        sourceIDs.compactMap { id in subscriptions.feeds.first { $0.id == id } }
    }

    private var feed: Feed? { feeds.first { $0.id == sourceID } ?? feeds.first }
    private var source: Source? {
        guard let feed, subscriptions.isDistinct(feed) else { return nil }
        return Source(feed)
    }
    private var wanted: [Episodes.SubscriptionItem] {
        selected.values.filter { sourceIDs.contains($0.source.id) && $0.source.matches(subscriptions) }
            .sorted { ($0.item.updated, $0.item.id) > ($1.item.updated, $1.item.id) }
    }
    private var visible: [ShelfItem] { source != nil && source == loadedSource ? rows : [] }
    private func isPicked(_ item: ShelfItem) -> Bool {
        guard let pick = selected[item.id] else { return false }
        return pick.source == loadedSource && pick.item.rev == item.rev
    }
    private var allSelected: Bool { !visible.isEmpty && visible.allSatisfy { isPicked($0) } }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                controls
                if let problem {
                    Note(text: problem, action: (t("重试", "Retry"), { retry += 1 }))
                }
                if loading, visible.isEmpty {
                    ProgressView(t("正在读取…", "Loading…")).frame(maxWidth: .infinity, minHeight: 64)
                } else if visible.isEmpty, problem == nil {
                    Note(text: feeds.isEmpty ? t("这些订阅已取消。", "These subscriptions were canceled.") : t("这个来源没有未读内容。", "There are no unread items from this source."))
                }
                ForEach(visible, id: \.id) { item in
                    Button { toggle(item) } label: { row(item) }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isPicked(item) ? .isSelected : [])
                    SubscriptionPaneRule()
                }
                if next != nil {
                    Button(t("显示更多", "Show more")) {
                        guard let source, loadedSource == source, let next else { return }
                        let request = generation
                        Task { await load(source, generation: request, after: next) }
                    }
                    .buttonStyle(RoomyButton())
                    .disabled(loading)
                }
                Button(t("查看整理计划 · \(wanted.count) 项", "Review plan · \(wanted.count) items")) { reviewing = true }
                    .buttonStyle(PrimaryButton())
                    .disabled(wanted.isEmpty || session.current !== connection)
                    .padding(.top, 10)
            }
            .padding(.horizontal, margin)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color.tone(.paper))
        .sparkDetailColumn()
        .navigationTitle(t("选择整理内容", "Select items to process"))
        .navigationBarTitleDisplayMode(.inline)
        .task(id: Load(source: source, retry: retry)) {
            let requested = source
            let request = UUID()
            generation = request
            (rows, next, problem, loadedSource, seen) = ([], nil, nil, requested, [])
            guard let requested else {
                if feed != nil { problem = t("来源名称重复，请先区分订阅名称。", "Rename duplicate subscriptions before processing.") }
                loading = false
                return
            }
            await load(requested, generation: request)
        }
        .onChange(of: episodes.jobs.filter(\.needsConfirmation).map(\.id)) { previous, current in
            // Saving a partial summary changes the revision. Require a fresh pick from the shelf.
            let changed = Set(current).subtracting(previous).intersection(selected.keys)
            guard !changed.isEmpty else { return }
            for id in changed { selected[id] = nil }
            retry += 1
        }
        .sheet(isPresented: $reviewing) {
            NavigationStack {
                SubscriptionPanePlan(subscriptions: subscriptions, connection: connection, episodes: episodes, sourceIDs: sourceIDs, selected: wanted)
            }
            .presentationDetents([.medium, .large])
            .presentationBackground(Color.tone(.paper))
        }
    }

    private var controls: some View {
        HStack {
            Menu {
                ForEach(feeds) { feed in Button(feed.title) { sourceID = feed.id } }
            } label: {
                Label(feed?.title ?? t("来源", "Source"), systemImage: "chevron.down")
                    .labelStyle(SubscriptionPaneTrailingIcon())
                    .frame(minHeight: 44)
            }
            .foregroundStyle(Color.tone(.accent))
            .accessibilityLabel(feed.map { t("当前来源：\($0.title)", "Current source: \($0.title)") } ?? t("选择来源", "Choose source"))
            .disabled(feeds.count < 2)
            Spacer(minLength: 6)
            Button(allSelected ? t("取消已选", "Clear visible selection") : t("全选已显示", "Select all shown")) {
                if allSelected { for item in visible { selected[item.id] = nil } }
                else if let source { for item in visible { selected[item.id] = .init(item, from: source) } }
            }
            .buttonStyle(RoomyButton()).font(.subheadline).disabled(visible.isEmpty)
        }
    }

    private func row(_ item: ShelfItem) -> some View {
        HStack(alignment: .top, spacing: 11) {
            let isSelected = isPicked(item)
            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .font(.title3).foregroundStyle(Color.tone(isSelected ? .accent : .muted))
                .frame(width: 24, height: 24).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: item.title).font(.subheadline.weight(.semibold)).foregroundStyle(Color.tone(.ink))
                Text(byline(item)).font(.footnote).foregroundStyle(Color.tone(.muted))
                if let summary = item.summary, !summary.isEmpty {
                    Text(verbatim: summary).font(.subheadline).foregroundStyle(Color.tone(.muted)).lineLimit(2)
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 44, alignment: .top)
        .padding(.vertical, 8)
        .contentShape(.rect)
    }

    private func byline(_ item: ShelfItem) -> String {
        let date = Date(timeIntervalSince1970: Double(item.published ?? item.updated)).formatted(date: .abbreviated, time: .omitted)
        return [item.source, date].compactMap { $0 }.joined(separator: " · ")
    }

    private func toggle(_ item: ShelfItem) {
        guard let source, source == loadedSource else { return }
        selected[item.id] = isPicked(item) ? nil : .init(item, from: source)
    }

    private func load(_ requested: Source, generation request: UUID, after cursor: String = "") async {
        guard session.current === connection, connection.isLocal, source == requested, generation == request else { return }
        loading = true
        problem = nil
        do {
            let page = try await connection.client.shelf(after: cursor, filter: ShelfFilter(source: requested.title, list: .unread))
            guard !Task.isCancelled, source == requested, generation == request, session.current === connection else { return }
            let candidates = page.items.filter { $0.kind == .doc && $0.away == nil && $0.source == requested.title }
            let owned = try await subscriptions.owned(candidates.map(\.id), by: [requested.id])
            guard !Task.isCancelled, source == requested, generation == request, session.current === connection else { return }
            var known = Set(rows.map(\.id))
            rows += candidates.filter { owned.contains($0.id) && known.insert($0.id).inserted }
            next = page.next.flatMap { seen.insert($0).inserted ? $0 : nil }
            loading = false
        } catch {
            guard !Task.isCancelled, source == requested, generation == request else { return }
            problem = t("没有读到这个来源的未读内容。", "Could not load unread items from this source.")
            loading = false
        }
    }
}

private struct SubscriptionPanePlan: View {
    let subscriptions: Subscriptions
    let connection: Connection
    let episodes: Episodes
    let sourceIDs: [Feed.ID]
    let selected: [Episodes.SubscriptionItem]
    @StudyLanguage private var t
    @Environment(MobileSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    @Environment(\.sparkMargin) private var margin
    @State private var reviewed: Episodes.SubscriptionPlan?
    @State private var choosing = false
    @State private var starting = false
    @State private var handoff: BatchRequest?
    @State private var output = false
    @State private var problem: String?

    private var current: [Episodes.SubscriptionItem] {
        selected.filter { sourceIDs.contains($0.source.id) && $0.source.matches(subscriptions) }
    }

    private var changed: String {
        t("整理条件已变化，请返回重新选择并确认。", "Conditions changed. Go back and confirm the selection again.")
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                if let reviewed {
                    let plan = reviewed.review
                    if plan.articles.isEmpty {
                        Note(text: t("没有可以整理的内容。", "No items are ready to process."))
                    }
                    ForEach(plan.articles, id: \.id) { article in
                        SubscriptionPaneCard {
                            VStack(alignment: .leading, spacing: 6) {
                                if let item = selected.first(where: { $0.item.id == article.id })?.item {
                                    Text([item.category, item.source].compactMap { $0 }.joined(separator: " / "))
                                        .font(.footnote).foregroundStyle(Color.tone(.muted))
                                }
                                Text(verbatim: article.title).font(.headline).foregroundStyle(Color.tone(.ink))
                                if reviewed.translationsOnly.contains(article.id) {
                                    Text(t("仅补译缺失段落，保留已有内容", "Translate missing paragraphs only and keep existing work"))
                                        .font(.footnote).foregroundStyle(Color.tone(.accent))
                                }
                            }
                            .padding(14)
                        }
                    }
                    if !plan.skipped.isEmpty { FormWords(skipped(plan)).font(.footnote) }
                    if !plan.articles.isEmpty { confirmation(reviewed) }
                } else if problem == nil {
                    ProgressView(t("正在核对整理条件…", "Checking which items can be processed…")).frame(maxWidth: .infinity, minHeight: 64)
                }
                if let problem { Note(text: problem) }
            }
            .padding(.horizontal, margin)
            .padding(.vertical, 14)
        }
        .background(Color.tone(.paper))
        .sparkDetailColumn()
        .navigationTitle(t("整理计划", "Processing plan"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(t("关闭", "Close"), systemImage: "xmark") { dismiss() }.labelStyle(.iconOnly)
            }
        }
        .task(id: current) {
            let requested = current
            (reviewed, problem) = (nil, nil)
            let checked = await episodes.subscriptionPlan(requested)
            guard !Task.isCancelled, requested == current else { return }
            if let checked { reviewed = checked } else { problem = changed }
        }
        .sheet(isPresented: $choosing) { ModelSheet(assistant: episodes.assistant) {} }
        .navigationDestination(isPresented: $output) { JobsView(episodes: episodes) }
    }

    private func confirmation(_ reviewed: Episodes.SubscriptionPlan) -> some View {
        let count = reviewed.review.articles.count
        let limit = session.spending.limit
        return VStack(alignment: .leading, spacing: 8) {
            if BatchLimit.isLarge(count, on: batchDevice) {
                Note(text: t("一次超过 \(BatchLimit.own(batchDevice)) 项，这台设备不自己做。", "This device does not process more than \(BatchLimit.own(batchDevice)) items at once."))
                Button(t("交给别处处理 · \(count)", "Hand over \(count) items")) {
                    Task {
                        let found = await session.batchItems(of: reviewed.review.articles.map(\.id))
                        handoff = BatchRequest(items: found.items, action: .process, unable: found.unable, articles: reviewed.review.articles.map(\.id))
                    }
                }
                .buttonStyle(PrimaryButton())
                .batchHandoff($handoff) { problem = $0 }
            } else if !session.spending.isOn || session.spending.isStopped() {
                Note(text: t("请在「我的 → 联网与花费」检查开关和今日剩余额度。", "Check the switch and today's budget in Me → Network and costs."))
            } else if let choice = episodes.assistant.choice {
                let service = choice.provider == .compatible ? choice.base : choice.provider.title
                let cost = Spending.dollars(limit)
                FormWords(t("所选正文或已有文字稿将发给 \(service) 的 \(choice.model) 生成小结、整理稿或补译，可能产生费用。计入每日上限 \(cost)，跨日或重启应用后需重新确认。", "Selected text or saved transcripts will be sent to \(choice.model) at \(service) for summaries, editing or missing translations. Charges count toward the daily limit of \(cost). Confirm again on a new day or after an app restart."))
                    .font(.footnote)
                Button(starting ? t("正在提交…", "Submitting…") : t("确认整理 \(count) 项", "Process \(count) items")) {
                    start(reviewed, choice: choice, limit: limit)
                }
                .buttonStyle(PrimaryButton())
                .disabled(starting || session.current !== connection)
            } else {
                Button(t("选择模型", "Choose model")) { choosing = true }.buttonStyle(PrimaryButton())
            }
        }
    }

    private func skipped(_ plan: Episodes.Plan) -> String {
        if !t.english { return plan.skipped + "。" }
        return [(plan.done, "already summarized or queued"),
                (plan.silent, "audio only, requires separate transcription"),
                (plan.unfit, "text unavailable or too short")]
            .filter { $0.0 > 0 }
            .map { "\($0.0) \($0.1)" }.joined(separator: " · ")
    }

    private func start(_ plan: Episodes.SubscriptionPlan, choice: ModelChoice, limit: Double) {
        guard !starting, session.current === connection, plan == reviewed else { return }
        let selection = current
        (starting, problem) = (true, nil)
        Task {
            defer { starting = false }
            guard selection == current, session.current === connection,
                  await episodes.startSubscription(plan, selection: selection, choice: choice, dailyLimit: limit) else {
                (reviewed, problem) = (nil, changed)
                return
            }
            if session.current === connection { output = true }
        }
    }
}

/// The source has been checked. Only the confirmed selection is written to the library.
struct SubscriptionPanePending: View {
    let subscriptions: Subscriptions
    let connection: Connection
    @State private var handoff: BatchRequest?
    @State private var sources: SubscriptionPendingSources
    @State private var visiblePage = false

    @StudyLanguage private var t
    @Environment(MobileSession.self) private var session
    @Environment(Place.self) private var place
    @Environment(SparkChrome.self) private var chrome
    @Environment(\.sparkMargin) private var margin
    @Environment(\.sparkForm) private var form
    @State private var selected = Set<Subscriptions.Candidate.ID>()
    @State private var plan: Plan?
    @State private var completed: Plan?
    @State private var receipt: Plan?
    @State private var collecting = false
    @State private var message: String?

    init(subscriptions: Subscriptions, connection: Connection, sourceIDs: Set<Feed.ID>, kind: String) {
        self.subscriptions = subscriptions
        self.connection = connection
        _sources = State(initialValue: SubscriptionPendingSources(subscriptions: subscriptions, sourceIDs: sourceIDs, kind: kind))
    }

    private struct Plan: Identifiable, Hashable {
        static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
        func hash(into hasher: inout Hasher) { hasher.combine(id) }

        let id = UUID()
        let items: [Subscriptions.Candidate]
    }

    private var kind: String { sources.kind }
    private var candidates: [Subscriptions.Candidate] { sources.candidates }
    private var ownsLibrary: Bool { session.current === connection && session.subscriptions === subscriptions }
    private var showsSourcesPanel: Bool {
        visiblePage && form == .pad && place.tab == .mine && ownsLibrary && receipt == nil
    }

    var body: some View {
        let pending = candidates
        let visible = pending.filter { sources.selection == nil || $0.feed == sources.selection }
        let wanted = pending.filter { selected.contains($0.id) }
        let shownKeys = Set(visible.map(\.id))
        let allSelected = !shownKeys.isEmpty && shownKeys.isSubset(of: selected)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                HStack {
                    sourceMenu(pending)
                    Spacer(minLength: 8)
                    Button(allSelected ? t("取消全选", "Clear shown") : t("全选", "Select all shown")) {
                        if allSelected { selected.subtract(shownKeys) }
                        else { selected.formUnion(shownKeys) }
                    }
                    .buttonStyle(RoomyButton())
                    .disabled(visible.isEmpty)
                }
                if let message { AccountNote(message).padding(.bottom, 8) }
                if visible.isEmpty {
                    AccountNote(t("这个范围没有待选内容。", "There are no pending items in this view."))
                        .padding(.vertical, 12)
                }
                ForEach(visible) { candidate in
                    candidateRow(candidate)
                    SubscriptionPaneRule()
                }
                Button(t("查看收录计划 · \(amount(wanted.count))", "Review collection · \(wanted.count)")) {
                    plan = Plan(items: wanted)
                }
                .buttonStyle(SubscriptionAction())
                .disabled(wanted.isEmpty || !ownsLibrary || collecting)
                .padding(.top, 14)
                .accessibilityIdentifier("spark.subscription.pending.plan")
            }
            .padding(.horizontal, margin)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color.tone(.paper))
        .sparkDetailColumn()
        .navigationTitle(t("选择收录内容", "Select items to collect"))
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: pending) {
            selected.formIntersection(Set(pending.map(\.id)))
            if let selection = sources.selection, !pending.contains(where: { $0.feed == selection }) {
                sources.choose(nil)
            }
        }
        .onAppear {
            visiblePage = true
            updateSourcesPanel()
        }
        .onDisappear {
            visiblePage = false
            chrome.hidePendingSources(sources)
        }
        .onChange(of: showsSourcesPanel) { updateSourcesPanel() }
        .sheet(item: $plan, onDismiss: presentReceipt) { draft in
            NavigationStack { review(draft) }
                .catalogPresentation(in: form, height: 380, detents: [.medium, .large])
                .interactiveDismissDisabled(collecting)
        }
        .navigationDestination(item: $receipt) { done in
            SubscriptionPaneReceipt(items: done.items, kind: kind).pageBar()
        }
    }

    private func updateSourcesPanel() {
        if showsSourcesPanel { chrome.showPendingSources(sources) }
        else { chrome.hidePendingSources(sources) }
    }

    private func sourceMenu(_ pending: [Subscriptions.Candidate]) -> some View {
        let choices = sources.choices
        let current = choices.first { $0.id == sources.selection }
        let name = current?.title ?? t("全部待选", "All pending")
        return Menu {
            Button {
                sources.choose(nil)
            } label: {
                let label = t("全部待选 · \(amount(pending.count))", "All pending · \(pending.count)")
                if sources.selection == nil { Label(label, systemImage: "checkmark") } else { Text(label) }
            }
            ForEach(choices) { choice in
                Button {
                    sources.choose(choice.id)
                } label: {
                    let label = t("\(choice.title) · \(amount(choice.count))", "\(choice.title) · \(choice.count)")
                    if sources.selection == choice.id { Label(label, systemImage: "checkmark") } else { Text(label) }
                }
            }
        } label: {
            let count = current?.count ?? pending.count
            Label(t("\(name) · \(amount(count))", "\(name) · \(count)"), systemImage: "chevron.down")
                .labelStyle(SubscriptionPaneTrailingIcon())
                .frame(minHeight: 44)
        }
        .foregroundStyle(Color.tone(.accent))
        .disabled(choices.count < 2)
    }

    private func candidateRow(_ candidate: Subscriptions.Candidate) -> some View {
        let key = candidate.id
        let checked = selected.contains(key)
        return Button {
            if checked { selected.remove(key) } else { selected.insert(key) }
        } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(Color.tone(checked ? .accent : .muted))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: candidate.title).font(.subheadline.weight(.semibold)).foregroundStyle(Color.tone(.ink))
                    Text(verbatim: candidate.source).font(.footnote).foregroundStyle(Color.tone(.muted))
                    if !candidate.summary.isEmpty {
                        Text(verbatim: candidate.summary).font(.subheadline).foregroundStyle(Color.tone(.muted)).lineLimit(2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .multilineTextAlignment(.leading)
            }
            .padding(.vertical, 12)
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(checked ? .isSelected : [])
    }

    private func review(_ draft: Plan) -> some View {
        AccountPage(t("收录计划", "Collection plan")) {
            ForEach(draft.items) { candidate in
                VStack(alignment: .leading, spacing: 5) {
                    Text(t("书架 / \(kind) / \(candidate.source)", "Library / \(candidate.source)"))
                        .font(.footnote).foregroundStyle(Color.tone(.muted))
                    Text(verbatim: candidate.title).font(.headline).foregroundStyle(Color.tone(.ink))
                }
                SubscriptionPaneRule()
            }
            AccountNote(t("只收录所选内容，未选的仍在待选列表。", "Only selected items are collected. Unselected items remain pending."))
        }
        .batchHandoff($handoff) { message = $0; plan = nil }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Button(collecting ? t("正在收录…", "Collecting…") : t("确认收录 \(amount(draft.items.count))", "Collect \(draft.items.count)")) {
                confirm(draft)
            }
            .buttonStyle(SubscriptionAction())
            .disabled(collecting || !ownsLibrary || subscriptions.progress != nil)
            .accessibilityIdentifier("spark.subscription.pending.confirm")
            .padding(.horizontal, margin)
            .padding(.vertical, 10)
            .background(Color.tone(.paper))
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(t("取消", "Cancel"), systemImage: "xmark") { plan = nil }
                    .labelStyle(.iconOnly)
                    .disabled(collecting)
            }
        }
    }

    private func confirm(_ draft: Plan) {
        guard !collecting, ownsLibrary, subscriptions.progress == nil else { return }
        let live = Dictionary(candidates.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        if BatchLimit.isLarge(draft.items.count, on: batchDevice) {
            let found = subscriptions.batchItems(draft.items)
            handoff = BatchRequest(items: found.items, action: .collect, unable: found.unable)
            return
        }
        guard draft.items.allSatisfy({ live[$0.id] == $0 }) else {
            plan = nil
            message = t("待选内容已变化，请重新核对收录计划。", "The pending list changed. Review the plan again.")
            return
        }
        collecting = true
        Task {
            let count = await subscriptions.collect(draft.items)
            collecting = false
            if ownsLibrary {
                selected.formIntersection(Set(candidates.map(\.id)))
                if count == draft.items.count {
                    completed = draft
                    message = nil
                } else {
                    message = subscriptions.problem ?? t("已收录 \(amount(count))，请核对仍待选的内容。", "Collected \(count). Check which items remain pending.")
                }
            }
            plan = nil
        }
    }

    private func presentReceipt() {
        if ownsLibrary { receipt = completed }
        completed = nil
    }

    private func amount(_ count: Int) -> String { kind == "播客" ? "\(count) 期" : "\(count) 篇" }
}


/// One queue owns the filter. The main menu and the iPad panel use the same candidate scope.
@MainActor @Observable final class SubscriptionPendingSources {
    struct Choice: Identifiable {
        let id: Feed.ID
        let title: String
        let count: Int
    }

    let kind: String
    private let subscriptions: Subscriptions
    private let sourceIDs: Set<Feed.ID>
    private(set) var selection: Feed.ID?

    init(subscriptions: Subscriptions, sourceIDs: Set<Feed.ID>, kind: String) {
        self.subscriptions = subscriptions
        self.sourceIDs = sourceIDs
        self.kind = kind
    }

    var candidates: [Subscriptions.Candidate] {
        subscriptions.pending(sourceIDs).filter { $0.kind == kind }
    }

    var choices: [Choice] {
        let grouped = Dictionary(grouping: candidates, by: \.feed)
        return subscriptions.feeds.compactMap { feed in
            guard let count = grouped[feed.id]?.count else { return nil }
            return Choice(id: feed.id, title: feed.title, count: count)
        }
    }

    func choose(_ id: Feed.ID?) {
        selection = id.flatMap { id in choices.contains(where: { $0.id == id }) ? id : nil }
    }
}

struct SubscriptionPaneReceipt: View {
    let items: [Subscriptions.Candidate]
    let kind: String
    @StudyLanguage private var t

    var body: some View {
        AccountPage(t("收录回执", "Collection receipt")) {
            ForEach(items) { item in
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: item.title).font(.subheadline.weight(.semibold))
                    Text(verbatim: "\(kind) · \(item.source)").font(.footnote).foregroundStyle(Color.tone(.muted))
                    Text(t("已收录", "Collected")).font(.footnote.weight(.medium)).foregroundStyle(Color.tone(.accent))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                SubscriptionPaneRule()
            }
        }
    }
}
