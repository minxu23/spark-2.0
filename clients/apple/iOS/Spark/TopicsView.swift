import SparkCore
import SparkMobile
import SwiftUI

/// The words of the cloud and where they stand, as in Spark 1.0 (`TagViews.swift`). The same tags always stand in the same places.
struct TopicCloud {
    struct Word: Identifiable {
        let topic: Topics.Topic
        let size: CGFloat
        let isHeavy: Bool
        /// The first third stands out most.
        let tier: Int
        var frame: CGRect
        var id: String { topic.name }
    }

    static let most = 63
    private static let sizes: ClosedRange<CGFloat> = 13...30, margin: CGFloat = 12
    private(set) var words = [Word]()
    private(set) var height: CGFloat = 0

    /// `topics` begin with those of most articles. Every word goes outward from the middle until it has room.
    init(_ topics: [Topics.Topic], width: CGFloat) {
        guard width > 0 else { return }
        let share = min(1, width * width / (350 * 350)), chosen = Array(topics.prefix(max(1, Int(CGFloat(Self.most) * share))))
        guard let low = chosen.last.map({ sqrt(Double($0.count)) }), let high = chosen.first.map({ sqrt(Double($0.count)) }) else { return }
        let scale = min(1.6, max(1, width / 400)), stretch: CGFloat = width > 500 ? 2.2 : 1.3
        for (place, topic) in chosen.enumerated() {
            let part = high > low ? CGFloat((sqrt(Double(topic.count)) - low) / (high - low)) : 0.5
            let size = scale * (Self.sizes.lowerBound + (Self.sizes.upperBound - Self.sizes.lowerBound) * part), isHeavy = place < (chosen.count + 7) / 8
            let text = (topic.name as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: size, weight: isHeavy ? .medium : .regular)])
            let box = CGSize(width: ceil(text.width) + 2, height: ceil(size * 1.15))
            // It still stands in the list of all tags.
            guard box.width <= width else { continue }
            var angle: CGFloat = 0
            while 2 * angle <= 6 * width {
                let frame = CGRect(x: width / 2 + stretch * 2 * angle * cos(angle) - box.width / 2, y: 2 * angle * sin(angle) - box.height / 2, width: box.width, height: box.height)
                if frame.minX >= 0, frame.maxX <= width, !words.contains(where: { $0.frame.insetBy(dx: -4, dy: -1).intersects(frame) }) {
                    words.append(Word(topic: topic, size: size, isHeavy: isHeavy, tier: place * 3 / chosen.count, frame: frame))
                    break
                }
                angle += 4 / max(2 * angle, 8)
            }
        }
        guard let top = words.map(\.frame.minY).min(), let bottom = words.map(\.frame.maxY).max() else { return }
        for index in words.indices { words[index].frame.origin.y += Self.margin - top }
        height = bottom - top + 2 * Self.margin
    }
}

struct TopicCloudView: View {
    let topics: [Topics.Topic]
    let open: (String) -> Void
    @State private var width: CGFloat = 0

    var body: some View {
        let cloud = TopicCloud(topics, width: width)
        // Measured beside the words, or they would keep the row as wide as it was before the phone was turned.
        Color.clear.frame(height: cloud.height).frame(maxWidth: .infinity)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .overlay(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    ForEach(cloud.words) { word in
                        Button { open(word.topic.name) } label: {
                            Text(verbatim: word.topic.name).font(.system(size: word.size, weight: word.isHeavy ? .medium : .regular)).lineLimit(1).fixedSize()
                                .foregroundStyle(Color.tone(word.tier == 0 ? .accent : word.tier == 1 ? .ink : .muted))
                                .frame(minWidth: 44).contentShape(.rect)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("\(word.topic.name)，\(word.topic.count) 篇")
                        .position(x: word.frame.midX, y: word.frame.midY)
                    }
                }
                .frame(width: width, height: cloud.height)
            }
    }
}

/// What the lists of topics are read from again.
struct TopicsKey: Equatable {
    let stamp, count: Int

    @MainActor init(_ connection: Connection, _ session: MobileSession) {
        (stamp, count) = (connection.store.stamp, session.subscriptions?.tallies.values.reduce(0) { $0 + $1.count } ?? 0)
    }
}

/// On the page of reports: the topics with several articles, and the way to all tags.
struct TopicsSection: View {
    let topics: Topics
    let open: (ReviewChoice) -> Void
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let cloud = topics.all.filter { $0.count >= SparkTags.least }
        Section {
            // The words of the cloud keep their size, so large letters get the list only.
            if !cloud.isEmpty, !size.isAccessibilitySize { TopicCloudView(topics: cloud) { open(.topic($0)) }.plainRow() }
            if topics.all.isEmpty { Text("写小结时会顺带给文章加标签，也可以在文章末尾自己加。").font(.meta).foregroundStyle(Color.tone(.muted)).plainRow() } else {
                Button { open(.topics) } label: { TopicRow(name: "全部标签", detail: "\(topics.all.count) 个") }.buttonStyle(.plain).linedRow(margin: 4)
            }
        } header: { SectionTitle("主题") }
    }
}

private struct TopicRow: View {
    let name, detail: String

    var body: some View {
        HStack {
            Text(verbatim: name).font(.rowTitle).foregroundStyle(Color.tone(.ink))
            Spacer(minLength: 12)
            Text(detail).font(.meta).foregroundStyle(Color.tone(.muted)).monospacedDigit()
            Image(systemName: "chevron.right").font(.footnote).foregroundStyle(Color.tone(.muted)).accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, minHeight: 44).contentShape(.rect)
    }
}

/// Every tag with the number of its articles.
struct AllTopicsView: View {
    let connection: Connection
    let episodes: Episodes
    @State private var topics: Topics?
    @State private var query = ""
    @State private var opened: String?
    @Environment(MobileSession.self) private var session

    var body: some View {
        let words = query.trimmingCharacters(in: .whitespaces), rows = topics?.all.filter { words.isEmpty || $0.name.localizedCaseInsensitiveContains(words) } ?? []
        List(rows) { topic in
            Button { opened = topic.name } label: { TopicRow(name: topic.name, detail: "\(topic.count) 篇") }.buttonStyle(.plain).linedRow(margin: 4)
        }
        .listStyle(.plain).scrollContentBackground(.hidden).background(Color.tone(.paper).ignoresSafeArea())
        .overlay { if topics != nil, rows.isEmpty { Text(verbatim: words.isEmpty ? "还没有标签" : "没找到「\(words)」").font(.callout).foregroundStyle(Color.tone(.muted)) } }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜标签")
        .navigationTitle("全部标签").navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $opened) { TopicView(name: $0, connection: connection, episodes: episodes) }
        .task(id: TopicsKey(connection, session)) { if let new = await episodes.topics() { topics = new } }
    }
}

/// The articles with one tag, from the newest on, a report about them and a discussion that keeps to them.
struct TopicView: View {
    let name: String
    let connection: Connection
    let episodes: Episodes
    @State private var articles: [Topics.Article]?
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
                    VStack(alignment: .leading, spacing: 5) {
                        Text(verbatim: article.title).font(.rowTitle).foregroundStyle(Color.tone(.ink)).lineLimit(3)
                        Text(verbatim: (article.source.isEmpty || article.source == article.kind ? [article.kind, article.day] : [article.source, article.kind, article.day]).joined(separator: " · "))
                            .font(.meta).foregroundStyle(Color.tone(.muted))
                    }
                    .multilineTextAlignment(.leading).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
                }
                .buttonStyle(.plain).linedRow()
            }
        }
        .listStyle(.plain).scrollContentBackground(.hidden).background(Color.tone(.paper).ignoresSafeArea())
        .overlay { if articles?.isEmpty == true { Text("这个标签下已经没有文章").font(.callout).foregroundStyle(Color.tone(.muted)) } }
        .navigationTitle(articles.map { "\(name) · \($0.count) 篇" } ?? name).navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $opened) { ReaderView(page: $0) }
        .navigationDestination(isPresented: $discussing) { DiscussionView(discussion: episodes.discussion(.tag(name))) }
        .sheet(item: $wish) { ReviewSheet(wish: $0, episodes: episodes) }
        .task(id: TopicsKey(connection, session)) { if let new = await episodes.topics() { articles = new.articles(on: name) } }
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
                    Section("标签") {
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
                    }
                    .listRowBackground(Color.tone(.soft))
                }
            }
            .foregroundStyle(Color.tone(.ink))
            .scrollContentBackground(.hidden).background(Color.tone(.paper))
            .navigationTitle("标签").navigationBarTitleDisplayMode(.inline)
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
