import SparkCore
import SparkMobile
import SwiftUI
import UniformTypeIdentifiers

/// One line on 「今天」: when the sources were asked last and what came, or how far the round is.
struct FeedStatus: View {
    let subscriptions: Subscriptions
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 8) {
                if subscriptions.progress != nil { ProgressView().controlSize(.small) }
                Text(simplified: subscriptions.problem ?? subscriptions.status).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").imageScale(.small).accessibilityHidden(true)
            }
            .font(.meta).foregroundStyle(Color.tone(subscriptions.problem == nil ? .muted : .warm)).frame(minHeight: 44).contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityHint("打开订阅")
    }
}

/// What a line at the head of 「今天」 leads to.
enum StatusPage: Identifiable {
    case feeds, jobs
    var id: Self { self }
}

struct StatusSheet: View {
    let page: StatusPage
    @Environment(MobileSession.self) private var session
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                switch page {
                case .feeds: if let subscriptions = session.subscriptions { SubscriptionsView(subscriptions: subscriptions) { dismiss() } }
                case .jobs: if let episodes = session.episodes { JobsView(episodes: episodes) }
                }
            }
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
        }
    }
}

extension Subscriptions {
    var hasStatus: Bool { !feeds.isEmpty || problem != nil }

    var status: String {
        if let progress { return "正在检查订阅，\(progress.done)/\(progress.total)" }
        guard let lastChecked else { return "订阅还没有检查过" }
        return lastChecked.formatted(.relative(presentation: .named)) + "检查过订阅" + (result.map { "，" + $0 } ?? "")
    }
}

/// The subscriptions of this phone by the groups that the person gave them, as in Spark 1.0.
struct SubscriptionsView: View {
    let subscriptions: Subscriptions
    /// Closes the sheet around it, if there is one, before a list of articles opens.
    var leave: () -> Void = {}
    @State private var kind = ""
    @State private var words = ""
    /// Groups that the person opened or closed by hand.
    @State private var turned = Set<String>()
    @State private var adding = false
    @State private var picking = false
    @State private var listing: Subscriptions.Listing?
    @State private var problem: String?
    @State private var changing: Feed.ID?
    @State private var wanted: [String]?
    @AppStorage("feeds.order") private var order = Subscriptions.Order.newest
    @Environment(Place.self) private var place
    @Environment(MobileSession.self) private var session

    private struct Group: Identifiable {
        let id: String
        let feeds: [Feed]
    }

    private var groups: [Group] {
        let words = words.trimmingCharacters(in: .whitespacesAndNewlines)
        let shown = subscriptions.feeds.filter {
            (kind.isEmpty || $0.kind == kind) && (words.isEmpty || $0.title.localizedCaseInsensitiveContains(words) || $0.group.localizedCaseInsensitiveContains(words))
        }
        return Dictionary(grouping: shown) { $0.group.isEmpty ? $0.kind : $0.group }.map { Group(id: $0.key, feeds: subscriptions.sorted($0.value, by: order)) }
            .sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
    }

    /// Short groups are open and long ones closed. A search opens all.
    private func isOpen(_ group: Group) -> Bool { !words.isEmpty || (group.feeds.count <= 8) != turned.contains(group.id) }

    var body: some View {
        let groups = groups
        List {
            Section {
                Text(simplified: subscriptions.status).font(.meta).foregroundStyle(Color.tone(.muted)).plainRow()
                if let problem = problem ?? subscriptions.problem { Note(text: problem).plainRow() }
                if subscriptions.damaged > 0 { Note(text: "有 \(subscriptions.damaged) 个订阅读不出来，文件仍在这台设备上。").plainRow() }
                if !subscriptions.failed.isEmpty, subscriptions.progress == nil {
                    Button("重试没有打开的 \(subscriptions.failed.count) 个") { Task { await subscriptions.check(Set(subscriptions.failed.map(\.id))) } }
                        .buttonStyle(RoomyButton()).plainRow()
                }
                if subscriptions.feeds.isEmpty {
                    Note(text: "还没有订阅。可以加网站、博客、播客、YouTube 频道或播放列表，新内容会直接收到这台设备上。", action: ("添加订阅", { adding = true })).plainRow()
                } else if Set(subscriptions.feeds.map(\.kind)).count > 1 {
                    Chips(choices: [("全部", "")] + Feed.kinds.map { ($0, $0) }, chosen: [kind]) { kind = $0 }.plainRow()
                }
            }
            if groups.isEmpty, !subscriptions.feeds.isEmpty { Note(text: "没有符合的订阅。").plainRow() }
            ForEach(groups) { group in
                Section {
                    if isOpen(group) {
                        ForEach(group.feeds) { feed in
                            FeedRow(feed: feed, tally: subscriptions.tally(feed)) { open(feed) } change: { changing = feed.id }
                                .itemRow(feed.id, selected: false)
                                .swipeActions { Button("检查") { Task { await subscriptions.check([feed.id]) } }.tint(Color.tone(.control)).disabled(subscriptions.progress != nil) }
                                .contextMenu {
                                    Button("检查这个订阅") { Task { await subscriptions.check([feed.id]) } }.disabled(subscriptions.progress != nil)
                                    Button("整理没读过的…") { summarize([feed]) }
                                    Button("设置") { changing = feed.id }
                                }
                        }
                    }
                } header: {
                    HStack(spacing: 8) {
                        FoldingTitle(group.id, detail: detail(group), isOpen: isOpen(group)) { turned.formSymmetricDifference([group.id]) }.disabled(!words.isEmpty)
                        Menu {
                            Button("只检查这一组") { Task { await subscriptions.check(Set(group.feeds.map(\.id))) } }.disabled(subscriptions.progress != nil)
                            Button("整理没读过的…") { summarize(group.feeds) }
                        }
                        // Inside the label, so that a finger may land beside the sign.
                        label: { Label("「\(group.id)」这一组", systemImage: "ellipsis.circle").labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44).contentShape(.rect) }
                        .textCase(nil)
                    }
                    .listRowInsets(EdgeInsets(top: 0, leading: 21, bottom: 0, trailing: 10))
                }
            }
            if !subscriptions.feeds.isEmpty {
                Section {
                    Toggle("打开 Spark 时自动检查", isOn: Binding(get: { subscriptions.isAutomatic }, set: { subscriptions.isAutomatic = $0 }))
                        .tint(Color.tone(.control)).plainRow()
                } footer: {
                    FormWords("距上次检查满一小时才会再检查。只读文字，不下载音频和视频。").plainRow()
                }
            }
        }
        .listStyle(.plain).scrollContentBackground(.hidden).background(Color.tone(.paper).ignoresSafeArea())
        .navigationTitle("订阅").navigationBarTitleDisplayMode(.inline)
        .searchable(text: $words, prompt: "搜索名称或分组")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if subscriptions.progress != nil { Button("停止", action: subscriptions.stop) } else if !subscriptions.feeds.isEmpty {
                    Button("全部检查", systemImage: "arrow.clockwise") { Task { await subscriptions.check() } }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu("排序", systemImage: "arrow.up.arrow.down") {
                    Picker("排序", selection: $order) { ForEach(Subscriptions.Order.allCases, id: \.self) { Text($0.title).tag($0) } }.pickerStyle(.inline)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu("添加", systemImage: "plus") {
                    Button("添加订阅") { adding = true }
                    Button("导入订阅清单") { picking = true }
                }
            }
        }
        .onAppear { subscriptions.open() }
        // New articles come with the last step of a round, and reading them changes the notes of this phone.
        .task(id: Counted(stamp: session.local?.store.stamp, isDone: subscriptions.progress == nil)) { await subscriptions.count() }
        .navigationDestination(item: $changing) { FeedView(subscriptions: subscriptions, id: $0) { open($0) } }
        .modifier(SummaryQuestion(wanted: $wanted))
        .onDisappear { subscriptions.forgetProblem() }
        .refreshable { await subscriptions.check() }
        .sheet(isPresented: $adding) { AddFeedView(subscriptions: subscriptions) }
        .sheet(isPresented: Binding(get: { listing != nil }, set: { if !$0 { listing = nil } })) {
            if let listing { ImportFeedsView(subscriptions: subscriptions, listing: listing) }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.xml, .json, .data]) { read($0) }
    }

    private struct Counted: Equatable {
        let stamp: Int?
        let isDone: Bool
    }

    private func detail(_ group: Group) -> String {
        let unread = subscriptions.unread(in: group.feeds)
        return unread > 0 ? "\(unread) 篇没读" : "\(group.feeds.count) 个"
    }

    /// Its articles, on the shelf.
    private func open(_ feed: Feed) {
        leave()
        place.open(source: feed.title)
    }

    private func summarize(_ feeds: [Feed]) { Task { wanted = await subscriptions.unread(of: feeds.map(\.title)) } }

    private func read(_ choice: Result<URL, any Error>) {
        guard case .success(let url) = choice else { return }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        problem = nil
        guard let data = try? Data(contentsOf: url), let list = subscriptions.listing(data) else {
            return problem = "这个文件里没有订阅清单。请选择 OPML 文件，或 Spark 1.0 的订阅清单。"
        }
        listing = list
    }
}

private extension Subscriptions.Order {
    var title: String {
        switch self {
        case .newest: "按最近更新"
        case .name: "按名称"
        case .unread: "未读多的在前"
        }
    }
}

/// Opens its articles. Its settings have a button of their own.
private struct FeedRow: View {
    let feed: Feed
    let tally: LocalLibrary.Tally?
    let open: () -> Void
    let change: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Button(action: open) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(verbatim: feed.title).font(.rowTitle).foregroundStyle(Color.tone(.ink))
                        Text(simplified: detail).font(.meta).foregroundStyle(Color.tone(feed.failure == nil ? .muted : .warm))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if let unread = tally?.unread, unread > 0 {
                        Text(unread, format: .number).font(.caption.weight(.semibold)).monospacedDigit().foregroundStyle(Color.tone(.onControl))
                            .padding(.horizontal, 7).padding(.vertical, 2).background(Color.tone(.control), in: Capsule())
                            .accessibilityLabel("\(unread) 篇没读")
                    }
                }
                .frame(minHeight: 44).contentShape(.rect)
            }
            .buttonStyle(.plain).accessibilityElement(children: .combine).accessibilityAddTraits(.isButton).accessibilityHint("打开它的文章")
            Button(action: change) { Label("「\(feed.title)」的设置", systemImage: "info.circle").labelStyle(.iconOnly).frame(width: 44) }
                // Under the sign of its group, which stands a little nearer to the edge.
                .buttonStyle(RoomyButton()).padding(.trailing, -11)
        }
    }

    private var detail: String {
        if let failure = feed.failure { return failure }
        guard let tally else { return feed.kind + (feed.checked == nil ? "，还没有检查" : "，还没有内容") }
        return "\(tally.count) 篇，" + Date(timeIntervalSince1970: Double(tally.latest)).formatted(.dateTime.month().day()) + "更新"
    }
}

/// One subscription: its articles, its name and what it leaves out.
private struct FeedView: View {
    let subscriptions: Subscriptions
    let id: UUID
    let open: (Feed) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(Place.self) private var place
    @State private var title = ""
    @State private var kind = ""
    @State private var group = ""
    @State private var skipsShorts = false
    @State private var removing = false

    private var feed: Feed? { subscriptions.feeds.first { $0.id == id } }

    var body: some View {
        Form {
            if let feed {
                Section {
                    Button("看它的文章") { open(feed) }.disabled(!isSame)
                    Button("现在检查") { Task { await subscriptions.check([id]) } }.disabled(subscriptions.progress != nil)
                } footer: {
                    FormWords(feed.failure ?? feed.checked.map { $0.formatted(.relative(presentation: .named)) + "检查过。" } ?? "还没有检查。")
                }
                .listRowBackground(Color.tone(.soft))
                Section {
                    TextField("名称", text: $title)
                    FeedPlace(subscriptions: subscriptions, kind: $kind, group: $group)
                    if feed.address.contains("youtube.com") { Toggle("跳过短视频", isOn: $skipsShorts).tint(Color.tone(.control)) }
                } footer: {
                    FormWords("改类型只影响以后收到的内容。")
                }
                .listRowBackground(Color.tone(.soft))
                Section {
                    Text(verbatim: feed.address).font(.meta).foregroundStyle(Color.tone(.muted)).textSelection(.enabled)
                    Button("退订", role: .destructive) { removing = true }
                }
                .listRowBackground(Color.tone(.soft))
            }
        }
        .scrollContentBackground(.hidden).background(Color.tone(.paper))
        .navigationTitle(feed?.title ?? "").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") {
                    let old = feed?.title
                    Task {
                        await subscriptions.change(id, title: title, kind: kind, group: group, skipsShorts: skipsShorts)
                        // Its articles stand under the new name now.
                        if let old, let new = feed?.title, new != old, place.base == ShelfFilter(source: old) { place.base = ShelfFilter(source: new) }
                        dismiss()
                    }
                }
                .disabled(isSame || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .onAppear { if let feed, kind.isEmpty { (title, kind, group, skipsShorts) = (feed.title, feed.kind, feed.group, feed.skipsShorts) } }
        .confirmationDialog("退订「\(feed?.title ?? "")」？", isPresented: $removing, titleVisibility: .visible) {
            Button("退订", role: .destructive) { subscriptions.remove(id); dismiss() }
        } message: { Text("已经收到的文章会留在资料库里。") }
    }

    private var isSame: Bool {
        guard let feed else { return true }
        return title == feed.title && kind == feed.kind && group == feed.group && skipsShorts == feed.skipsShorts
    }
}

/// The part of the shelf and the group of a subscription.
private struct FeedPlace: View {
    let subscriptions: Subscriptions
    @Binding var kind: String
    @Binding var group: String

    var body: some View {
        Picker("类型", selection: $kind) { ForEach(Feed.kinds, id: \.self) { Text($0).tag($0) } }
        HStack {
            TextField("分组（可选）", text: $group)
            if !subscriptions.groups.isEmpty {
                Menu("选已有的") { ForEach(subscriptions.groups, id: \.self) { name in Button(name) { group = name } } }
            }
        }
    }
}

/// An address first, then what lies there, and only then the subscription.
private struct AddFeedView: View {
    let subscriptions: Subscriptions
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var offer: Subscriptions.Offer?
    @State private var title = ""
    @State private var kind = ""
    @State private var group = ""
    @State private var start = 5
    @State private var problem: String?
    @State private var search: Task<Void, Never>?
    @State private var saving = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("网址", text: $address, axis: .vertical).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .onSubmit(look)
                    if search != nil {
                        HStack(spacing: 10) { ProgressView(); Text("正在查找…").foregroundStyle(Color.tone(.muted)) }
                    } else if offer == nil {
                        Button("查找", action: look).disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                } footer: {
                    FormWords(problem ?? "网站或博客首页、RSS 地址、Apple 播客节目页、YouTube 频道或播放列表。")
                }
                .listRowBackground(Color.tone(.soft))
                if let offer {
                    Section {
                        TextField("名称", text: $title)
                        FeedPlace(subscriptions: subscriptions, kind: $kind, group: $group)
                        Stepper("先收最近 \(start) 篇", value: $start, in: 0...Subscriptions.firstLimit)
                    } footer: {
                        FormWords("更早的不收。" + (subscriptions.isAutomatic ? "以后打开 Spark 时自动收新内容。" : "以后检查时再收新内容。"))
                    }
                    .listRowBackground(Color.tone(.soft))
                    if !offer.recent.isEmpty {
                        Section { ForEach(Array(offer.recent.enumerated()), id: \.offset) { Text(verbatim: $0.element).font(.callout) } } header: { FormWords("最近的内容") }
                            .listRowBackground(Color.tone(.soft))
                    }
                }
            }
            .scrollContentBackground(.hidden).background(Color.tone(.paper))
            .navigationTitle("添加订阅").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("添加", action: add).disabled(offer == nil || saving) }
            }
            .onChange(of: address) {
                search?.cancel()
                (offer, problem, search) = (nil, nil, nil)
            }
            .onDisappear { search?.cancel() }
        }
    }

    private func look() {
        guard search == nil, offer == nil else { return }
        problem = nil
        let asked = address
        search = Task {
            do {
                let found = try await subscriptions.look(asked)
                guard !Task.isCancelled else { return }
                (offer, title, kind) = (found, found.title, found.kind)
            } catch {
                guard !Task.isCancelled else { return }
                problem = error.localizedDescription
            }
            search = nil
        }
    }

    private func add() {
        guard let offer, !saving else { return }
        saving = true
        Task {
            let isDone = await subscriptions.add(offer, title: title, kind: kind, group: group, start: start)
            saving = false
            if isDone { dismiss() } else { problem = subscriptions.problem ?? "没有添加成功，请再试一次。" }
        }
    }
}

private struct ImportFeedsView: View {
    let subscriptions: Subscriptions
    let listing: Subscriptions.Listing
    @Environment(\.dismiss) private var dismiss
    @State private var start = 1

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("可以导入", value: "\(listing.count) 个")
                    if listing.known > 0 { LabeledContent("已经订阅", value: "\(listing.known) 个") }
                    if listing.left > 0 { LabeledContent("没有订阅地址，不导入", value: "\(listing.left) 个") }
                }
                .listRowBackground(Color.tone(.soft))
                Section {
                    Stepper("每个来源先收 \(start) 篇", value: $start, in: 0...5)
                } footer: {
                    FormWords("导入后会逐个检查，来源多时要几分钟，可以随时停止。")
                }
                .listRowBackground(Color.tone(.soft))
            }
            .labeledContentStyle(QuietContent())
            .scrollContentBackground(.hidden).background(Color.tone(.paper))
            .navigationTitle("导入订阅清单").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("导入") { subscriptions.add(listing, start: start); dismiss() }.disabled(listing.count == 0) }
            }
        }
    }
}
