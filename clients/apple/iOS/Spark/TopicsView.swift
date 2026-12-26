import SparkCore
import SparkMobile
import SwiftUI

/// What the lists of topics are read from again.
struct TopicsKey: Equatable {
    let stamp, count: Int

    @MainActor init(_ connection: Connection, _ session: MobileSession) {
        (stamp, count) = (connection.store.stamp, session.subscriptions?.tallies.values.reduce(0) { $0 + $1.count } ?? 0)
    }
}

private struct TopicRow: View {
    let name, detail: String

    var body: some View {
        HStack {
            Text(verbatim: name).lettered(.shelf).foregroundStyle(Color.tone(.ink))
            Spacer(minLength: 12)
            Text(detail).lettered(.status).foregroundStyle(Color.tone(.muted)).monospacedDigit()
            Chevron()
        }
        .frame(maxWidth: .infinity, minHeight: 44).contentShape(.rect)
    }
}

/// A row that leads on.
private struct Entry: View {
    let name: String
    var detail = ""
    var isLast = false
    let open: () -> Void

    var body: some View {
        Button(action: open) { TopicRow(name: name, detail: detail) }.buttonStyle(.plain).linedRow(top: 5, bottom: 5, isLast: isLast)
    }
}

/// Reads the topics again whenever tags or the choices about them changed.
private struct Counting: ViewModifier {
    let connection: Connection
    let episodes: Episodes
    @Binding var topics: Topics?
    @Environment(MobileSession.self) private var session

    func body(content: Content) -> some View {
        content.task(id: TopicsKey(connection, session)) { if let new = await episodes.topics() { topics = new } }
    }
}

private extension View {
    func counts(_ connection: Connection, _ episodes: Episodes, into topics: Binding<Topics?>) -> some View { modifier(Counting(connection: connection, episodes: episodes, topics: topics)) }

    /// A page that is reached from the topics.
    func topicPage(_ title: String) -> some View { pageList().solidTop().smallTitle(title).subPage() }
}

/// Where a tap on this page leads.
private enum TopicStep: Hashable {
    case topic(String), marks, alike, search
}

/// The topics of the library, reached from the shelf: the cloud, what the last seven days were about, all tags and the alike ones.
struct TopicsPage: View {
    let connection: Connection
    let episodes: Episodes
    /// Where it stands first in a stack of its own, the way back to the shelf.
    var back: (() -> Void)?
    @State private var topics: Topics?
    @State private var step: TopicStep?
    /// Nil for every kind.
    @State private var kind: Topics.Kind?
    @State private var byFresh = false
    @State private var shown = 40
    @State private var showsSingles = false
    @Environment(\.dynamicTypeSize) private var size
    @Environment(Place.self) private var place

    var body: some View {
        List {
            if let topics {
                // The words of the cloud keep their size, so large letters get the list only.
                if !size.isAccessibilitySize { TopicCloudView(topics: topics.all) { step = .topic($0) }.plainRow() }
                WeekTopic(connection: connection) {
                    // What 「全部文章」 there sets has to be a change.
                    place.review = nil
                    step = .marks
                }
                tags(topics)
                if !topics.alike.isEmpty {
                    SectionTitle("整理").plainRow()
                    Entry(name: "相近主题", detail: "\(topics.alike.count.words) 组", isLast: true) { step = .alike }
                }
            }
        }
        .pageList().centred().solidTop()
        .smallTitle("主题")
        .toolbar {
            if let back { ToolbarItem(placement: .topBarLeading) { Button("书架", systemImage: "chevron.backward", action: back).tint(Color.tone(.ink)) } }
            ToolbarItem(placement: .topBarTrailing) { Button("搜索主题", image: .search) { step = .search }.tint(Color.tone(.ink)) }
        }
        .subPage()
        .navigationDestination(item: $step) { destination($0) }
        .counts(connection, episodes, into: $topics)
        .onChange(of: kind) { (shown, showsSingles) = (40, false) }
        .onChange(of: byFresh) { (shown, showsSingles) = (40, false) }
    }

    @ViewBuilder private func tags(_ topics: Topics) -> some View {
        let ofKind = kind.map(topics.of) ?? topics.all
        // A long list keeps those with a single article behind one row.
        let folds = !topics.isSmall && !byFresh
        let several = folds ? ofKind.filter { $0.count > 1 } : ofKind, singles = folds ? ofKind.filter { $0.count == 1 } : []
        let sorted = byFresh ? several.sorted { $0.fresh != $1.fresh ? $0.fresh > $1.fresh : $0.count > $1.count } : several
        let rows = showsSingles ? sorted + singles : sorted
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("全部标签").lettered(.section).foregroundStyle(Color.tone(.ink)).accessibilityAddTraits(.isHeader)
            Text("\(ofKind.count)").font(.subheadline).foregroundStyle(Color.tone(.muted)).monospacedDigit()
            Spacer(minLength: 0)
            if !topics.all.isEmpty {
                Menu {
                    Picker("排列", selection: $byFresh) {
                        Text("按篇数").tag(false)
                        Text("近 30 天新增").tag(true)
                    }
                } label: {
                    HStack(spacing: 4) { Text(byFresh ? "近 30 天新增" : "按篇数"); Image(systemName: "chevron.down").imageScale(.small).accessibilityHidden(true) }
                        .lettered(.action).foregroundStyle(Color.tone(.accent)).frame(minHeight: 36).contentShape(.rect)
                }
            }
        }
        .listRowInsets(EdgeInsets(top: 18, leading: 21, bottom: 3, trailing: 21)).listRowSeparator(.hidden).listRowBackground(PageRowGround())
        if topics.all.isEmpty {
            Note(text: "暂无主题。写小结时会顺带给文章加标签，也可以在文章末尾自己加。").plainRow()
        } else {
            Chips(choices: [(title: "全部", value: Topics.Kind?.none)] + Topics.Kind.allCases.map { (title: $0.title, value: Optional($0)) }, chosen: [kind]) { kind = $0 }.plainRow()
            if ofKind.isEmpty { Note(text: "暂无主题。打开一个主题，可以在「更多」里改分类。").plainRow() }
        }
        // Two beside each other, one with very large letters. A row for each pair, so that a long list is made as it is scrolled.
        let across = size.isAccessibilitySize ? 1 : 2, visible = Array(rows.prefix(shown))
        ForEach(Array(stride(from: 0, to: visible.count, by: across)), id: \.self) { first in
            HStack(alignment: .top, spacing: 22) {
                ForEach(0..<across, id: \.self) { place in
                    if first + place < visible.count { tag(visible[first + place]) } else { Color.clear.frame(maxWidth: .infinity, maxHeight: 1) }
                }
            }
            .listRowInsets(EdgeInsets(top: 0, leading: 21, bottom: 0, trailing: 21)).listRowSeparator(.hidden).listRowBackground(PageRowGround())
        }
        if rows.count > shown { Button("继续显示，还有 \((rows.count - shown).words) 个") { shown += 40 }.buttonStyle(RoomyButton()).plainRow() }
        if !singles.isEmpty, !showsSingles { Entry(name: "仅 1 篇的主题", detail: "\(singles.count.words) 个", isLast: true) { showsSingles = true } }
    }

    private func tag(_ one: Topics.Topic) -> some View {
        Button { step = .topic(one.name) } label: {
            HStack(spacing: 8) {
                Text(verbatim: one.name).lettered(.tag).foregroundStyle(Color.tone(.ink)).lineLimit(2).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Text(byFresh && one.fresh > 0 ? "新增 \(one.fresh.words)" : "\(one.count.words)").lettered(.meta).foregroundStyle(Color.tone(.muted)).monospacedDigit().layoutPriority(1)
            }
            .frame(maxWidth: .infinity, minHeight: 46).contentShape(.rect)
            .overlay(alignment: .bottom) { Color.tone(.rule).frame(height: 1) }
        }
        // A row with several buttons would otherwise answer to every tap at once.
        .buttonStyle(.plain)
        .accessibilityLabel("\(one.name)，\(one.count) 篇")
    }

    @ViewBuilder private func destination(_ step: TopicStep) -> some View {
        switch step {
        case .topic(let name): TopicView(name: name, connection: connection, episodes: episodes)
        case .marks: WeekMarksPage(connection: connection)
        case .alike: AlikePage(connection: connection, episodes: episodes)
        case .search: TopicFindPage(connection: connection, episodes: episodes)
        }
    }
}

/// What the person read and marked in the last seven days, and the topic with the most highlights.
private struct WeekTopic: View {
    let connection: Connection
    let open: () -> Void
    @State private var back: LookBack?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let back, let top = back.top {
                Text("近 7 天，阅读 \(back.read.words) 篇，划线 \(back.marked.words) 处").lettered(.status).foregroundStyle(Color.tone(.muted))
                SectionTitle(top.name)
                Text("划线最多的主题，共 \(top.quotes.count.words) 处").lettered(.summary).foregroundStyle(Color.tone(.muted))
                HStack(spacing: 24) {
                    Button("查看划线", action: open)
                    Button("不准确") { Task { await connection.dismiss(topic: top.name) } }
                }
                .buttonStyle(RoomyButton()).font(.callout.weight(.semibold))
            }
        }
        .task(id: connection.stamp) { if let new = await connection.lookBack() { back = new } }
        .plainRow()
    }
}

/// Tags that perhaps mean the same. Each pair is merged by hand, and can be taken back.
private struct AlikePage: View {
    let connection: Connection
    let episodes: Episodes
    @State private var topics: Topics?
    @Environment(Place.self) private var place

    var body: some View {
        let pairs = topics?.alike ?? []
        List {
            if topics != nil {
                Text("\(pairs.count.words) 组").lettered(.status).foregroundStyle(Color.tone(.muted)).plainRow()
                if pairs.isEmpty { Note(text: "暂无相近主题。").plainRow() }
            }
            ForEach(pairs) { pair in
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: pair.one.name).lettered(.shelf).foregroundStyle(Color.tone(.ink))
                    Text(verbatim: "\(pair.one.count.words) 篇，另有「\(pair.other.name)」\(pair.other.count.words) 篇").lettered(.meta).foregroundStyle(Color.tone(.muted))
                    HStack(spacing: 24) {
                        Button("合并") { merge(pair) }
                        Button("不是同一个") {
                            Task { await episodes.setApart(pair) }
                            place.undo = Undo(text: "以后不再列出这一组") { Task { await episodes.setApart(pair, false) } }
                        }
                    }
                    .buttonStyle(RoomyButton()).font(.callout.weight(.semibold))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .linedRow(isLast: pair.id == pairs.last?.id)
            }
        }
        .topicPage("相近主题")
        .counts(connection, episodes, into: $topics)
    }

    private func merge(_ pair: Topics.Alike) {
        let merge = connection.merge(topic: pair.other.name, into: pair.one.name)
        place.undo = Undo(text: "已把「\(pair.other.name)」合并到「\(pair.one.name)」") { connection.unmerge(merge) }
    }
}

/// Looks for topics by their names. Before the first word it lists what grew lately.
private struct TopicFindPage: View {
    let connection: Connection
    let episodes: Episodes
    @State private var topics: Topics?
    @State private var typed = ""
    @State private var topic: String?
    @FocusState private var typing: Bool

    var body: some View {
        let words = typed.trimmingCharacters(in: .whitespaces), rows = topics?.search(typed) ?? []
        List {
            if topics != nil, words.isEmpty, !rows.isEmpty { SectionTitle("近 30 天").plainRow() }
            ForEach(rows.prefix(100)) { one in Entry(name: one.name, detail: words.isEmpty ? "新增 \(one.fresh.words) 篇" : "\(one.count.words) 篇") { topic = one.name } }
            if topics != nil, !words.isEmpty, rows.isEmpty { Note(text: "没找到「\(words)」").plainRow() }
        }
        .topicPage("搜索主题")
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack(spacing: 10) {
                Image(.search).accessibilityHidden(true)
                TextField("搜索主题", text: $typed).focused($typing).autocorrectionDisabled().textInputAutocapitalization(.never)
                    .foregroundStyle(Color.tone(.ink)).frame(minHeight: 44)
                if !typed.isEmpty {
                    Button("清空", systemImage: "xmark.circle.fill") { typed = ""; typing = true }.labelStyle(.iconOnly).buttonStyle(.plain).frame(minWidth: 44, minHeight: 44).contentShape(.rect)
                }
            }
            .foregroundStyle(Color.tone(.muted))
            .padding(.horizontal, 16).frame(minHeight: 46).background(Color.tone(.side), in: RoundedRectangle(cornerRadius: 23, style: .continuous))
            .padding(.horizontal, 21).padding(.vertical, 6).background(Color.tone(.paper))
        }
        .navigationDestination(item: $topic) { TopicView(name: $0, connection: connection, episodes: episodes) }
        .counts(connection, episodes, into: $topics)
        .onAppear { if topic == nil { typing = true } }
    }
}

/// The articles with one tag, from the newest on, a report about them and a discussion that keeps to them.
struct TopicView: View {
    let name: String
    let connection: Connection
    let episodes: Episodes
    @State private var articles: [Topics.Article]?
    @State private var kind = Topics.Kind.technology
    @State private var opened: ReaderPage?
    @State private var discussing = false
    @State private var wish: ReviewWish?
    @Environment(MobileSession.self) private var session

    var body: some View {
        let reports = episodes.jobs.filter { if case .review(let review) = $0.work { review.kind == .tag && review.topic == name } else { false } }
        List {
            if let count = articles?.count, count > 0 {
                Text("\(count.words) 篇").lettered(.meta).foregroundStyle(Color.tone(.muted)).plainRow()
                HStack(spacing: 24) {
                    if count >= SparkTags.least { Button("写综述") { wish = ReviewWish(kind: .tag, topic: name) } }
                    Button("讨论") { discussing = true }
                }
                .buttonStyle(RoomyButton()).font(.callout).plainRow()
            }
            ForEach(reports.filter { $0.state != .done }) { ReviewJobRow(job: $0, episodes: episodes).plainRow() }
            // The older ones are on the page of reports.
            if let done = reports.last(where: { $0.state == .done }) {
                Button { opened = connection.page(ShelfItem.Key(kind: .doc, id: done.id)) } label: { Text("综述写好了，打开看看").frame(maxWidth: .infinity, alignment: .leading) }
                    .buttonStyle(RoomyButton()).font(.callout).plainRow()
            }
            ForEach(articles ?? []) { article in
                Button { opened = connection.page(ShelfItem.Key(kind: .doc, id: article.id)) } label: {
                    PlainRow(article.title, (article.source.isEmpty || article.source == article.kind ? [article.kind, article.day] : [article.kind, article.source, article.day]).joined(separator: "，"))
                }
                .buttonStyle(.plain).linedRow()
            }
        }
        .pageList().solidTop()
        .overlay { if articles?.isEmpty == true { Text("这个标签下已经没有文章").font(.callout).foregroundStyle(Color.tone(.muted)) } }
        .smallTitle(name)
        .subPage()
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu("更多", systemImage: "ellipsis.circle") {
                    Picker("分类", selection: Binding(get: { kind }, set: { new in kind = new; Task { await episodes.setKind(name, new) } })) {
                        ForEach(Topics.Kind.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                }
            }
        }
        .navigationDestination(item: $opened) { ReaderView(page: $0) }
        .navigationDestination(isPresented: $discussing) { DiscussionView(discussion: episodes.discussion(.tag(name))).countsAsReading() }
        .sheet(item: $wish) { ReviewSheet(wish: $0, episodes: episodes) }
        .task(id: TopicsKey(connection, session)) { if let new = await episodes.topics() { (articles, kind) = (new.articles(on: name), new.kind(name)) } }
    }
}

/// Which tags an article has. Every one that was used before is there to choose, as in 「移到主题」 of Spark 1.0.
struct TagSheet: View {
    let connection: Connection
    let article: ShelfItem.Key
    @State private var picked = [String]()
    @State private var before = [String]()
    @State private var used = [String]()
    @State private var new = ""
    @Environment(\.dismiss) private var dismiss

    private var name: String? { SparkTags.cleaned(new) }
    private var isFull: Bool { picked.count >= SparkTags.most }
    /// What stands in the field counts too, because nobody types it to throw it away.
    private var result: [String] { picked + (name.map { picked.contains($0) || isFull ? [] : [$0] } ?? []) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        TextField("新标签", text: $new).submitLabel(.done).onSubmit(add)
                        Button("添加", action: add).buttonStyle(RoomyButton()).disabled(name == nil || isFull)
                    }
                } footer: { FormWords(isFull ? "一篇最多 \(SparkTags.most) 个标签。" : "一篇可以有几个标签。写小结时模型也会给标签，你去掉的不会再加回来。") }
                .listRowBackground(Color.tone(.soft))
                if !used.isEmpty || !picked.isEmpty {
                    Section {
                        ForEach(picked.filter { !used.contains($0) } + used, id: \.self) { tag in
                            let isOn = picked.contains(tag)
                            Button { if isOn { picked.removeAll { $0 == tag } } else { picked.append(tag) } } label: {
                                HStack {
                                    Text(verbatim: tag).foregroundStyle(Color.tone(.ink))
                                    Spacer()
                                    if isOn { Image(systemName: "checkmark").foregroundStyle(Color.tone(.accent)).accessibilityHidden(true) }
                                }
                                .frame(minHeight: 44).contentShape(.rect)
                            }
                            .buttonStyle(.plain).disabled(!isOn && isFull).accessibilityAddTraits(isOn ? .isSelected : [])
                        }
                    } header: { FormWords("标签") }
                    .listRowBackground(Color.tone(.soft))
                }
            }
            .foregroundStyle(Color.tone(.ink))
            .scrollContentBackground(.hidden).background(Color.tone(.paper))
            .smallTitle("标签")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("完成", action: save).disabled(result == before) }
            }
        }
        .presentationDetents([.medium, .large])
        .onAppear {
            guard used.isEmpty, picked.isEmpty else { return }
            (picked, before, used) = (connection.store.record(article).tags, connection.store.record(article).tags, connection.usedTags)
        }
    }

    private func add() {
        guard let name, !isFull else { return }
        if !picked.contains(name) { picked.append(name) }
        new = ""
    }

    /// Only what was changed here, because another device or a model may have given others meanwhile.
    private func save() {
        let added = result.filter { !before.contains($0) }, gone = Set(before).subtracting(result)
        connection.retag([article]) { $0.filter { !gone.contains($0) } + added }
        dismiss()
    }
}
