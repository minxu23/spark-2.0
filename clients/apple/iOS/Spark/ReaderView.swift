import SparkCore
import SparkMobile
import SwiftUI

struct ReaderView: View {
    let page: ReaderPage
    @State private var top: Int?
    /// Until the page stands at its place, where it scrolls says nothing about what was read.
    @State private var placed = false
    @State private var ending = false
    /// The block the page last rested on. A new width moves the text before anyone hears of it, and the page with it.
    @State private var rest: Int?
    @State private var turns = 0
    /// How far below the top edge the block stands that the page is going to.
    @State private var offset: CGFloat?
    @State private var marking = Marking()
    @State private var panel = false
    @State private var styling = false
    @State private var listing = false
    @Environment(Place.self) private var place
    @Environment(\.scenePhase) private var phase
    @Environment(\.colorScheme) private var system
    /// Percent, because the metric rounds to parts of a point.
    @ScaledMetric(relativeTo: .body) private var percent = 100.0

    /// Whether the notes stand beside the text.
    private var wide: Bool { place.wide }

    private var look: Look {
        let style = appearance.style
        return Look(style: style, size: style.size * percent / 100, dark: style.sheet.scheme(system) == .dark,
                    palette: appearance.palette, fonts: FontShelf.shared.version)
    }

    private var paper: Color { appearance.style.sheet.color ?? Color.tone(.paper) }

    var body: some View {
        content
            .environment(\.look, look)
            .environment(\.colorScheme, appearance.style.sheet.scheme(system))
            .environment(marking)
            .background(paper)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(paper, for: .navigationBar)
            .toolbarColorScheme(appearance.style.sheet == .theme ? nil : appearance.style.sheet.scheme(system), for: .navigationBar)
            .toolbar { tools }
            .inspector(isPresented: Binding(get: { panel && wide }, set: { if wide { panel = $0 } })) {
                NotesPanel(page: page) {}.environment(marking).inspectorColumnWidth(min: 300, ideal: 340, max: 390)
            }
            // The inspector stands in a container of its own, which also leaves room for a keyboard.
            .background { paper.ignoresSafeArea() }
            .paperBehindTabs(paper)
            .sheet(isPresented: Binding(get: { panel && !wide }, set: { if !wide { panel = $0 } })) {
                NavigationStack {
                    NotesPanel(page: page) { panel = false }.environment(marking)
                        // Beside the text it would name the article's own bar.
                        .navigationTitle("笔记").navigationBarTitleDisplayMode(.inline)
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { panel = false } } }
                }
                .presentationDetents([.medium, .large])
                .sheet(item: Binding(get: { wide ? nil : marking.note }, set: { marking.note = $0 })) { NoteEditor(page: page, id: $0.id) }
            }
            .sheet(item: Binding(get: { panel && !wide ? nil : marking.note }, set: { marking.note = $0 })) { NoteEditor(page: page, id: $0.id) }
            .sheet(isPresented: $styling) {
                NavigationStack {
                    StyleView().toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { styling = false } } }
                }
                .presentationDetents([.medium, .large]).presentationBackgroundInteraction(.enabled(upThrough: .medium))
            }
            .onChange(of: panel && wide) { place.notesBeside = $1 }
            .onDisappear { if panel { place.notesBeside = false } }
            .sheet(isPresented: $listing) { FilesView(page: page) }
            .sheet(item: $marking.footnote) { footnote in
                FootnoteView(label: footnote.id, text: page.footnote(footnote.id))
            }
            .fullScreenCover(item: $marking.file) { FileCover(page: page, name: $0.name) }
            .task { await page.open() }
            .task {
                FontShelf.shared.prepare(appearance.style.body)
                FontShelf.shared.prepare(appearance.style.heading)
            }
            .onChange(of: phase) {
                if phase == .active { Task { await page.open() } }
            }
    }

    @ViewBuilder private var content: some View {
        if page.document != nil {
            article
        } else if let problem = page.problem {
            ScrollView {
                Note(text: problem, action: ("重试", { Task { await page.open() } })).padding(21)
            }
        } else {
            ProgressView("正在读取…").frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ToolbarContentBuilder private var tools: some ToolbarContent {
        if page.document != nil {
            let state = page.state, outline = page.outline
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { page.set(.starred, state.starred != true) } label: {
                    // A Label loses the background of its icon in a toolbar.
                    Image(.star).padding(4)
                        .background(Color.tone(state.starred == true ? .mark : .paper).opacity(state.starred == true ? 1 : 0), in: Circle())
                }
                .accessibilityLabel("星标")
                .accessibilityAddTraits(state.starred == true ? .isSelected : [])
                Button("阅读与外观", systemImage: "textformat.size") { styling = true }
                Button("笔记", image: .notes) { panel.toggle() }
                Menu("更多", systemImage: "ellipsis.circle") {
                    // The one under the title is out of reach in the middle of a text.
                    if page.sections.count > 1 { drafts.pickerStyle(.inline) }
                    if outline.count > 1 {
                        Menu("目录") {
                            ForEach(outline) { heading in
                                Button(String(repeating: "　", count: max(0, heading.level - (outline.map(\.level).min() ?? 1))) + heading.title) {
                                    page.go(to: page.section, block: heading.id)
                                }
                            }
                        }
                    }
                    Toggle("稍后再读", isOn: Binding(get: { state.later == true }, set: { page.set(.later, $0) }))
                    Toggle("已读", isOn: Binding(get: { state.read == true }, set: { page.set(.read, $0) }))
                    if page.item.kind == .doc { Button("附件") { listing = true } }
                }
            }
        }
    }

    private var article: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                heading.id(-1)
                if page.current.isEmpty {
                    Note(text: "这份资料没有可读的文字。")
                }
                ForEach(page.current) { block in
                    BlockView(block: block, page: page)
                        .background {
                            if !placed, block.id == page.placeID {
                                Color.clear.onGeometryChange(for: CGFloat.self) { $0.frame(in: .scrollView).minY } action: { offset = $0 }
                                    .onDisappear { offset = nil }
                            }
                        }
                }
                Color.clear.frame(height: 1).id(-2).onAppear { ending = true }.onDisappear { ending = false }.accessibilityHidden(true)
            }
            .scrollTargetLayout()
            .frame(maxWidth: appearance.style.width)
            .padding(.horizontal, appearance.style.margin).padding(.bottom, 60)
            .frame(maxWidth: .infinity)
        }
        .scrollPosition(id: $top, anchor: .top)
        // Each draft is its own scroll view, so changing to the other one keeps both places.
        .id(page.section)
        .opacity(placed ? 1 : 0)
        .task(id: Landing(section: page.section, jumps: page.jumps, rev: page.document?.rev, turns: turns)) { await land() }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { _ in
            guard let rest else { return }
            page.placeID = rest
            turns += 1
        }
        .task(id: Rest(top: top, placed: placed)) {
            guard placed, let top, top != -2, (try? await Task.sleep(for: .milliseconds(300))) != nil else { return }
            rest = top
        }
        // On its way to its place a page may pass the end.
        .onChange(of: placed && ending) { if $1 { page.reachedEnd() } }
        .onChange(of: top) { if placed, top != -2 { page.placeID = top } }
        .task(id: page.document?.rev) { await page.loadPictures() }
    }

    private var drafts: some View {
        Picker("稿件", selection: Binding(get: { page.section }, set: page.show)) {
            ForEach(page.sections, id: \.self) { Text($0.title(page.item.kind)).tag($0) }
        }
    }

    /// What makes the page go somewhere, as opposed to its own scrolling.
    private struct Landing: Equatable {
        let section: ReadingSection
        let jumps: Int
        let rev: Int?
        let turns: Int
    }

    private struct Rest: Equatable {
        let top: Int?
        let placed: Bool
    }

    /// Goes to the place of the page. A long text has only guessed heights where it was not shown yet, so one
    /// jump can miss by many screens. Each one measures more of the text; it is there once two agree.
    private func land() async {
        guard let place = page.placeID else { placed = true; return }
        (placed, offset, rest) = (false, nil, place)
        var last: CGFloat?
        for _ in 0..<12 {
            top = nil
            guard (try? await Task.sleep(for: .milliseconds(30))) != nil else { return }
            top = place
            guard (try? await Task.sleep(for: .milliseconds(60))) != nil else { return }
            if let offset, let last, abs(offset - last) < 1 { break }
            last = offset
        }
        placed = true
    }

    private var heading: some View {
        let style = appearance.style
        return VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: page.document?.title ?? page.item.title)
                .font(Font(FontShelf.shared.font(style.heading, size: look.size * 1.42 * style.headings.scale, weight: .semibold)))
                .lineSpacing(look.size * 0.28)
                .foregroundStyle(Color.tone(style.tinted ? .accent : .ink))
                .accessibilityAddTraits(.isHeader)
                .textSelection(.enabled)
            Text([page.item.category.flatMap { $0.isEmpty ? nil : $0 } ?? (page.item.kind == .job ? "节目" : "文章"), page.item.source ?? "",
                  Date(timeIntervalSince1970: Double(page.document?.updated ?? page.item.updated)).formatted(date: .long, time: .omitted)]
                .filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.meta).foregroundStyle(Color.tone(.muted))
            if page.sections.count > 1 {
                drafts.pickerStyle(.segmented).fixedSize()
            }
            if page.lostQuote { Note(text: "原文已经改动，没有找到引用的那一段。") }
            if let problem = page.problem { Note(text: problem, action: ("重试", { Task { await page.open() } })) }
            if let problem = page.notesProblem { Note(text: problem) }
        }
        .foregroundStyle(Color.tone(.ink))
        .padding(.top, 16).padding(.bottom, 24)
    }
}

private struct FootnoteView: View {
    let label: String
    let text: String?
    @Environment(\.dismiss) private var dismiss

    private var words: AttributedString {
        var words = text.map(ArticleText.inline) ?? "没有找到这条脚注。"
        words.languageIdentifier = "zh-Hans"
        return words
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(words).textSelection(.enabled)
                    .foregroundStyle(Color.tone(.ink)).frame(maxWidth: .infinity, alignment: .leading).padding(21)
            }
            .background(Color.tone(.paper))
            .navigationTitle("脚注 \(label)").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
        .presentationDetents([.medium])
    }
}

private extension ReadingSection {
    func title(_ kind: ResourceKind) -> String {
        switch self {
        case .summary: "小结"
        case .body: kind == .job ? "整理稿" : "正文"
        }
    }
}
