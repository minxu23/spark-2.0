import SparkCore
import SparkMobile
import SwiftUI

/// The reader and the PDF viewer both keep text off the hinge.
struct ReadingPaneLayout {
    let form: SparkForm
    let frame: CGRect
    let fold: Fold?
    var width: CGFloat { frame.width }

    var inline: Bool { (form == .pad && width >= 680) || (form != .phone && hinge != nil) }
    var rail: CGFloat { form == .pad ? SparkForm.padRailWidth(width) - 1 : min(284, max(244, width * 0.32)) }
    var hinge: Fold? {
        // Duo reserves a rail beyond this view. Its trailing edge is not the window edge.
        guard let fold else { return nil }
        let strip = Fold(start: fold.start - frame.minX, end: fold.end - frame.minX, window: width)
        guard strip.start >= 280, width - strip.end >= 230 else { return nil }
        return strip
    }
}

struct ReadingTab: View {
    @Environment(\.sparkForm) private var form
    let title: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title).font(.subheadline.weight(form == .duo ? (selected ? .medium : .regular) : .semibold))
                .foregroundStyle(Color.tone(selected ? .accent : .muted))
                .fixedSize(horizontal: true, vertical: false)
                .frame(minHeight: form == .duo ? 44 : 47)
                .overlay(alignment: .bottom) {
                    if selected { Color.tone(.accent).frame(height: 2) }
                }
                .frame(minWidth: 44).contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }
}

enum ReadingPanelTab: Hashable { case peers, chapters, notes, shelf }

/// Use the shelf's own categorization, including the year of a conference.
struct ReadingPeers {
    let title: String
    let source: String
    let prompt: String
    let kind: CatalogKind

    @MainActor init?(_ page: ReaderPage) {
        guard let connection = page.connection, connection.hasFilters, !page.isOver else { return nil }
        let item = page.state
        guard let category = CatalogKind(rawValue: item.category ?? "") else { return nil }
        kind = category
        if let media = MediaIndex.Kind(rawValue: category.rawValue) {
            let key = MediaIndex.Source(item, kind: media)
            guard !["未标注节目", "未标注会议"].contains(key.series) else { return nil }
            title = media == .podcast ? "往期" : "同场"
            prompt = media == .podcast ? "搜索本节目" : "搜索同场资料"
            source = key.title
        } else if let name = item.source, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            title = "同源"
            prompt = "搜索同源文章"
            source = name
        } else { return nil }
    }
}

struct ReadingPaneContext: View {
    let page: ReaderPage
    let peers: ReadingPeers?
    let headings: [ReaderPage.Heading]
    let whereabouts: Whereabouts
    let hasRelated: Bool
    @Binding var selection: ReadingPanelTab?
    @Binding var query: String
    @Binding var count: Int?
    let go: (ContentsView.Goal) -> Void
    let open: (ShelfItem) -> Void
    let follow: () -> Void

    @ReadingLanguage private var label
    @Environment(\.sparkForm) private var form

    private var active: ReadingPanelTab {
        let tab = selection ?? .peers
        return tab == .peers && peers == nil ? .chapters : tab
    }

    var body: some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                tabs
                ScrollView(.horizontal) { tabs }.scrollIndicators(.hidden).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, form == .pad ? 28 : 18).padding(.trailing, form == .pad ? 44 : 18)
            Color.tone(.rule).frame(height: 1)
            switch active {
            case .peers:
                if let peers, let connection = page.connection {
                    ReadingPeerList(peers: peers, connection: connection, key: page.item.key, query: $query, count: $count, open: open)
                }
            case .chapters:
                ContentsView(page: page, chapters: headings, whereabouts: whereabouts, hasRelated: hasRelated, go: go,
                             openNotes: { selection = .notes }, follow: follow)
            case .notes:
                NotesPanel(page: page, follow: follow)
            case .shelf:
                ReadingShelf(page: page)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color.tone(.paper))
    }

    private var tabs: some View {
        HStack(spacing: 4) {
            if let peers {
                ReadingTab(title: label.peers(peers), selected: active == .peers) { selection = .peers }
                Spacer(minLength: 0)
            }
            ReadingTab(title: label("章节", "Chapters"), selected: active == .chapters) { selection = .chapters }
            Spacer(minLength: 0)
            ReadingTab(title: label("笔记", "Notes"), selected: active == .notes) { selection = .notes }
            Spacer(minLength: 0)
            ReadingTab(title: label("书架", "Library"), selected: active == .shelf) { selection = .shelf }
        }
    }
}

private struct ReadingPeerList: View {
    let peers: ReadingPeers
    let connection: Connection
    @ReadingLanguage private var label
    @Environment(\.sparkForm) private var form
    let key: ShelfItem.Key
    @Environment(CatalogState.self) private var catalog
    @Binding var query: String
    @Binding var count: Int?
    let open: (ShelfItem) -> Void

    var body: some View {
        let directory = catalog.directory(connection, peers.kind)
        // The source can be renamed or merged. Membership follows the same article key as the shelf.
        let group = directory.snapshot.groups.first { group in group.all.contains { $0.key == key } }
        let all = group.map { group in group.all.filter { !group.overviewKeys.contains($0.key) } } ?? []
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let rows = term.isEmpty ? all : all.filter {
            $0.title.localizedCaseInsensitiveContains(term) || $0.author?.localizedCaseInsensitiveContains(term) == true
        }
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: group?.source.title ?? peers.source).font(.headline).lineLimit(3).foregroundStyle(Color.tone(.ink))
                Spacer(minLength: 4)
                if directory.loaded, !directory.hasMore, directory.problem == nil {
                    Text("\(group?.items.count ?? 0) " + (peers.kind == .podcast ? label("期", "episodes") : label("篇", "items")))
                        .font(.footnote).foregroundStyle(Color.tone(.muted)).fixedSize()
                }
            }
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").accessibilityHidden(true)
                TextField(label(peers.prompt, peers.kind == .podcast ? "Search episodes" : peers.kind == .meeting ? "Search this event" : "Search source"), text: $query).foregroundStyle(Color.tone(.ink)).autocorrectionDisabled()
                if !query.isEmpty {
                    Button(label("清除", "Clear"), systemImage: "xmark.circle.fill") { query = "" }.labelStyle(.iconOnly).frame(minHeight: 44)
                }
            }
            .font(.subheadline).foregroundStyle(Color.tone(.muted))
            .padding(.horizontal, 10).frame(minHeight: 44).background(Color.tone(.soft), in: .rect(cornerRadius: 11))
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        if let problem = directory.problem {
                            Note(text: problem, action: ("重试", { Task { await directory.load(refresh: true) } }))
                        }
                        ForEach(rows, id: \.key) { row in
                            line(connection.merged(row)).id(row.key)
                        }
                        if directory.loading {
                            ProgressView().frame(maxWidth: .infinity).padding()
                        } else if directory.hasMore && directory.problem == nil {
                            Button(label("加载更多", "Load more")) { Task { await directory.finishPages() } }
                        } else if rows.isEmpty && directory.loaded && directory.problem == nil {
                            Text(term.isEmpty ? label("暂无资料", "No items") : label("没有匹配的标题或作者", "No matching titles or authors")).font(.callout).foregroundStyle(Color.tone(.muted)).padding(.vertical)
                        }
                    }
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: rows.contains { $0.key == key } && term.isEmpty, initial: true) {
                    if $1 { proxy.scrollTo(key, anchor: .center) }
                }
                .refreshable { await directory.load(refresh: true) }
            }
        }
        .padding(.leading, form == .pad ? 28 : 18).padding(.trailing, form == .pad ? 44 : 18).padding(.top, 16)
        .onChange(of: directory.loaded && !directory.hasMore && directory.problem == nil ? group?.items.count : nil, initial: true) {
            count = $1
        }
        .task(id: directory.revision) {
            if connection.isLocal || !directory.loaded || directory.hasMore { await directory.load() }
        }
    }

    private func line(_ row: ShelfItem) -> some View {
        let active = row.key == key
        let date = row.published ?? row.updated
        return Button { open(row) } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    if active { Circle().frame(width: 6, height: 6) }
                    if active { Text(label("正在阅读", "Reading")) }
                    else if row.read == true { Text(label("已读", "Read")) }
                    Spacer()
                    if date > 0 { Text(Date(timeIntervalSince1970: Double(date)), format: .dateTime.month(.defaultDigits).day()) }
                }
                .font(.caption).foregroundStyle(Color.tone(active ? .accent : .muted))
                Text(verbatim: row.title).font(.subheadline.weight(active ? .semibold : .regular))
                    .foregroundStyle(Color.tone(active ? .accent : .ink)).lineLimit(3)
                    .multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(10)
            .background(Color.tone(.accent).opacity(active ? 0.1 : 0), in: .rect(cornerRadius: 11))
            .contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
    }
}

struct ReadingShelf: View {
    let page: ReaderPage
    @Environment(Place.self) private var place
    @Environment(SparkChrome.self) private var chrome
    @Environment(CatalogState.self) private var catalog
    @Environment(Vault.self) private var vault
    @ReadingLanguage private var words
    var leave: () -> Void = {}

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if page.connection?.hasLists == true {
                    label(words("收藏", "Saved"))
                    row(words("星标", "Starred"), "star", ShelfFilter(list: .starred))
                    row(words("稍后再读", "Read later"), "bookmark", ShelfFilter(list: .later))
                    row(words("读书笔记", "Reading notes"), "note.text", ShelfFilter(list: .notes))
                    row(words("最近阅读", "Recent"), "clock", ShelfFilter(list: .recent))
                }
                label(words("书架", "Library"))
                if page.connection?.hasFilters == true {
                    row(words("剪藏", "Clippings"), "scissors", ShelfFilter(category: "剪藏"))
                    row(words("随手记", "Quick notes"), "pencil", ShelfFilter(category: "随手记"))
                    row(words("会议", "Conferences"), "calendar", ShelfFilter(category: "会议"))
                    row(words("播客", "Podcasts"), "mic", ShelfFilter(category: "播客"))
                    row(words("论文", "Papers"), "doc.text", ShelfFilter(category: "论文"))
                    row(words("信息", "News"), "newspaper", ShelfFilter(category: "信息"))
                    row(words("报告", "Reports"), "chart.bar", ShelfFilter(category: "报告"))
                }
                if page.isLocal {
                    Color.tone(.rule).frame(height: 1).padding(.vertical, 10)
                    Button {
                        navigate(ShelfFilter())
                        place.base = nil
                        place.vault = true
                    } label: {
                        Label(vault.isOpen ? words("保险箱 · 已解锁", "Vault · Unlocked") : words("保险箱 · 已锁定", "Vault · Locked"),
                              systemImage: vault.isOpen ? "lock.open" : "lock")
                            .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading).contentShape(.rect)
                    }.buttonStyle(.plain)
                }
                Color.tone(.rule).frame(height: 1).padding(.vertical, 10)
                row(words("全部资料", "All items"), "books.vertical", ShelfFilter())
                if page.connection?.hasFilters == true { row(words("简报", "Briefings"), "sun.max", ShelfFilter(category: "简报")) }
            }
            .padding(.horizontal, 22)
        }
    }

    private func label(_ title: String) -> some View {
        Text(title).font(.headline).foregroundStyle(Color.tone(.muted)).padding(.top, 20).padding(.bottom, 6)
    }

    private func navigate(_ base: ShelfFilter) {
        chrome.readerPanelOpen = false
        // The shelf's focus queue owns a nested reader outside place.shelf.
        // Remove that whole destination before applying a new shelf filter.
        chrome.shelfFocusing = false
        leave()
        catalog.source = nil
        catalog.original = nil
        place.keptSteps = nil
        place.steps = GatheredSteps()
        place.searching = false
        place.search = (page.connection?.joint ?? page.connection)?.list(base).query ?? ""
        place.open(base)
    }

    private func row(_ title: String, _ icon: String, _ base: ShelfFilter) -> some View {
        Button { navigate(base) } label: {
            Label(title, systemImage: icon).frame(maxWidth: .infinity, minHeight: 46, alignment: .leading).contentShape(.rect)
        }
        .buttonStyle(.plain).foregroundStyle(Color.tone(.ink))
    }
}
