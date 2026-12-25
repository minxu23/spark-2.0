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
    case topic(String), kind(Topics.Kind, single: Bool), alike, search
}

/// The topics of the library: what grew lately, the three kinds and the alike ones. A short list stands there as a whole.
struct TopicsPage: View {
    let connection: Connection
    let episodes: Episodes
    @State private var topics: Topics?
    @State private var step: TopicStep?

    var body: some View {
        List {
            if let topics {
                Text("\(topics.all.count.words) 个").lettered(.status).foregroundStyle(Color.tone(.muted)).plainRow()
                if topics.all.isEmpty { Note(text: "暂无主题。写小结时会顺带给文章加标签，也可以在文章末尾自己加。").plainRow() }
                if topics.isSmall {
                    ForEach(topics.all) { one in Entry(name: one.name, detail: "\(one.count.words) 篇") { step = .topic(one.name) } }
                } else {
                    if !topics.latest.isEmpty { SectionTitle("近 30 天").plainRow() }
                    ForEach(topics.latest) { one in Entry(name: one.name, detail: "新增 \(one.fresh.words) 篇") { step = .topic(one.name) } }
                    SectionTitle("分类").plainRow()
                    ForEach(Topics.Kind.allCases, id: \.self) { kind in Entry(name: kind.title, detail: "\(topics.of(kind).count.words) 个") { step = .kind(kind, single: false) } }
                }
                if !topics.alike.isEmpty {
                    SectionTitle("整理").plainRow()
                    Entry(name: "相近主题", detail: "\(topics.alike.count.words) 组", isLast: true) { step = .alike }
                }
            }
        }
        .pageList().solidTop()
        .besidePages(.topics, search: "搜索主题") { step = .search }
        .navigationDestination(item: $step) { destination($0) }
        .counts(connection, episodes, into: $topics)
    }

    @ViewBuilder private func destination(_ step: TopicStep) -> some View {
        switch step {
        case .topic(let name): TopicView(name: name, connection: connection, episodes: episodes)
        case .kind(let kind, let single): KindPage(kind: kind, isSingle: single, connection: connection, episodes: episodes)
        case .alike: AlikePage(connection: connection, episodes: episodes)
        case .search: TopicFindPage(connection: connection, episodes: episodes)
        }
    }
}

/// The topics of one kind, or only those with a single article.
private struct KindPage: View {
    let kind: Topics.Kind
    let isSingle: Bool
    let connection: Connection
    let episodes: Episodes
    @State private var topics: Topics?
    @State private var shown = 40
    @State private var topic: String?
    @State private var singles = false

    var body: some View {
        let all = topics?.of(kind) ?? [], rows = all.filter { ($0.count == 1) == isSingle }
        List {
            if topics != nil {
                Text("\((isSingle ? rows.count : all.count).words) 个").lettered(.status).foregroundStyle(Color.tone(.muted)).plainRow()
                if all.isEmpty { Note(text: "暂无主题。打开一个主题，可以在「更多」里改分类。").plainRow() }
            }
            ForEach(rows.prefix(shown)) { one in Entry(name: one.name, detail: "\(one.count.words) 篇") { topic = one.name } }
            if rows.count > shown { Button("继续显示，还有 \((rows.count - shown).words) 个") { shown += 40 }.buttonStyle(RoomyButton()).plainRow() }
            if !isSingle, all.count > rows.count { Entry(name: "仅 1 篇的主题", detail: "\((all.count - rows.count).words) 个", isLast: true) { singles = true } }
        }
        .topicPage(isSingle ? "\(kind.title)，仅 1 篇" : kind.title)
        .navigationDestination(item: $topic) { TopicView(name: $0, connection: connection, episodes: episodes) }
        .navigationDestination(isPresented: $singles) { KindPage(kind: kind, isSingle: true, connection: connection, episodes: episodes) }
        .counts(connection, episodes, into: $topics)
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
            .padding(.horizontal, 16).frame(minHeight: 46).background(Color.tone(.side), in: RoundedRectangle(cornerRadius: 23))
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
        .smallTitle(articles.map { "\(name) · \($0.count.words) 篇" } ?? name)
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
