import SparkCore
import SparkMobile
import SwiftUI

struct ReaderView: View {
    let page: ReaderPage
    @State private var position = Position()
    @State private var moves = 0
    /// Until the page stands at its place, where it scrolls says nothing about what was read.
    @State private var placed = false
    @State private var ending = false
    @State private var turns = 0
    /// How far below the top edge the block stands that the page is going to.
    @State private var offset: CGFloat?
    /// The block the page went to last, which begins a row of its own.
    @State private var start: Int?
    @Environment(\.accessibilityVoiceOverEnabled) private var spoken
    @State private var marking = Marking()
    @State private var panel = false
    @State private var own = UUID()
    @State private var width: CGFloat = 0
    /// The tab this article was opened on.
    @State private var home: Place.Tab?
    @State private var styling = false
    @State private var listing = false
    @State private var wording = false
    /// The part of the transcript that a search found.
    @State private var part: Int?
    @State private var rewriting = false
    @State private var listening = false
    @State private var asking = false
    @State private var citing = false
    @State private var proving = false
    @State private var outlining = false
    /// The same for every article that has translations.
    @AppStorage("reading.language") private var chosen = Bilingual.Language.both
    /// Until the person chooses again, because a passage was asked for that the choice hides.
    @State private var showsBoth = false
    private var language: Bilingual.Language { showsBoth ? .both : chosen }
    @State private var editor: DocumentEditor?
    @State private var archiving = false
    @State private var archiveProblem: String?
    @Environment(\.dismiss) private var dismiss
    /// An article that this report quotes.
    @State private var cited: ReaderPage?
    @Environment(Place.self) private var place
    @Environment(MobileSession.self) private var session
    @Environment(\.colorScheme) private var system
    @Environment(\.scenePhase) private var phase
    /// Percent, because the metric rounds to parts of a point.
    @ScaledMetric(relativeTo: .body) private var percent = 100.0
    @Environment(\.legibilityWeight) private var weight

    /// Whether the notes stand beside the text.
    private var roomy: Bool { place.roomy }

    private var look: Look {
        let style = appearance.style
        return Look(style: style, size: style.size * percent / 100, dark: style.sheet.scheme(system) == .dark,
                    palette: appearance.palette, fonts: FontShelf.shared.version, bold: weight == .bold)
    }

    private var paper: Color { appearance.style.sheet.color ?? Color.tone(.paper) }

    var body: some View {
        textAndNotes
            .environment(\.look, look)
            .environment(\.colorScheme, appearance.style.sheet.scheme(system))
            .environment(marking)
            .background(paper)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(paper, for: .navigationBar)
            .toolbarColorScheme(appearance.style.sheet == .theme ? nil : appearance.style.sheet.scheme(system), for: .navigationBar)
            .toolbar { tools }
            .background { paper.ignoresSafeArea() }
            .paperBehindTabs(paper)
            .onAppear { place.readers += 1 }
            .onDisappear { place.readers -= 1 }
            .sheet(isPresented: Binding(get: { panel && !roomy }, set: { if !roomy { panel = $0 } })) {
                NavigationStack {
                    NotesPanel(page: page) { panel = false }.environment(marking)
                        .modifier(UndoBar(page: page, marking: marking))
                        // Beside the text it would name the article's own bar.
                        .smallTitle("笔记")
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { panel = false } } }
                }
                .presentationDetents([.medium, .large])
                .sheet(item: Binding(get: { roomy ? nil : marking.note }, set: { marking.note = $0 })) { NoteEditor(page: page, id: $0.id, made: $0.made, marking: marking) }
            }
            .sheet(item: Binding(get: { panel && !roomy ? nil : marking.note }, set: { marking.note = $0 })) { NoteEditor(page: page, id: $0.id, made: $0.made, marking: marking) }
            .sheet(isPresented: $styling) {
                NavigationStack {
                    StyleView().toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { styling = false } } }
                }
                .presentationDetents([.medium, .large]).presentationBackgroundInteraction(.enabled(upThrough: .medium))
            }
            // Only one sheet can be there, so the text under it is for looking.
            .onChange(of: styling) { marking.isStyling = $1 }
            .onChange(of: panel && roomy) { takeRoom($1) }
            .onAppear {
                page.show(true)
                if home == nil { home = place.tab }
                takeRoom(panel && roomy)
            }
            .onDisappear {
                takeRoom(false)
                page.show(false)
                Task { await page.leave() }
            }
            .sheet(isPresented: $listing) { FilesView(page: page) }
            .sheet(isPresented: $wording) { if let episodes = page.episodes { WordsOfEpisode(id: page.item.id, episodes: episodes, original: page.original, start: part) } }
            .sheet(isPresented: $asking) {
                if let episodes = page.episodes {
                    NavigationStack {
                        DiscussionView(discussion: episodes.discussion(.article(page.item.id)))
                            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { asking = false } } }
                    }
                }
            }
            // Who only glanced at it did not read it.
            .task(id: phase == .active && page.document != nil) {
                guard phase == .active, page.isLocal, page.document != nil, (try? await Task.sleep(for: ReaderPage.stay)) != nil else { return }
                page.stayed()
            }
            .sheet(isPresented: $proving) {
                if let clipper = page.clipper, let address = clipper.proof(for: page.original) { ProofView(clipper: clipper, id: page.item.id, address: address) }
            }
            .sheet(isPresented: $citing) {
                OriginView(page: page) { chosen in
                    citing = false
                    cited = chosen
                }
            }
            .navigationDestination(item: $cited) { ReaderView(page: $0) }
            .sheet(item: $editor) { editor in
                EditorView(editor: editor) { key in
                    // A copy opens on top of the article it came from.
                    if key != page.item.key { cited = page.sibling(key) }
                }
            }
            // A search found something beside the text.
            .onChange(of: page.aside, initial: true) {
                switch page.aside {
                case .notes: panel = true
                case .words(let place): (part, wording) = (place, true)
                case nil: return
                }
                page.aside = nil
            }
            // A note may stand on the text that is hidden.
            .onChange(of: page.isAsked, initial: true) {
                guard page.isAsked else { return }
                page.isAsked = false
                if let block = page.placeID, !page.shows(block, in: language) { showsBoth = true }
            }
            .sheet(isPresented: $outlining) { OutlineView(page: page, language: language).presentationDetents([.medium, .large]) }
            .confirmationDialog("用模型重新写一次？", isPresented: $rewriting, titleVisibility: .visible) {
                Button("重新写") { page.episodes?.start(page.item.id, title: page.document?.title ?? page.item.title) }
            } message: {
                Text("文字会再发给 \(page.episodes?.assistant.choice?.model ?? "模型")，可能再产生一次费用。写好后换掉上一次写的内容，你自己改过的那一份会留在下面。")
            }
            .modifier(ListenQuestion(shown: $listening, offer: page.episodes?.offers[page.item.id]) { language in
                page.episodes?.start(page.item.id, title: page.document?.title ?? page.item.title, listens: language)
            })
            .confirmationDialog("移到废纸篓？", isPresented: $archiving, titleVisibility: .visible) {
                Button("移到废纸篓", role: .destructive, action: archive)
            } message: {
                Text(trashWords)
                    + Text(page.hasDraft ? "没保存的修改会留在「我的」里。" : "")
            }
            .alert("没有划线", isPresented: Binding(get: { marking.failure != nil }, set: { if !$0 { marking.failure = nil } })) {} message: { Text(simplified: marking.failure ?? "") }
            .sheet(item: $marking.footnote) { footnote in
                FootnoteView(label: footnote.id, text: page.footnote(footnote.id))
            }
            .fullScreenCover(item: $marking.file) { FileCover(page: page, name: $0.name) }
            .task {
                await page.open()
                await page.clipper?.look(page.item.id)
            }
            .handsOver(page.document == nil ? nil : page.item.kind.rawValue + page.item.id) { [page] in await page.handOver() }
            .task {
                FontShelf.shared.prepare(appearance.style.body)
                FontShelf.shared.prepare(appearance.style.heading)
            }
            .modifier(Followed(page: page))
            .onChange(of: page.isOver) { if $1 { dismiss() } }
    }

    /// Its name in the lists that are on the screen.
    private var name: ShelfItem.Key { session.current?.name(of: page) ?? page.item.key }

    /// This phone and the service have different texts of it.
    private var versions: [Connection.Version] { session.current?.isLocal == true ? session.local?.versions(of: name) ?? [] : [] }

    private var versionPicker: some View {
        Picker("版本", selection: Binding(get: { name }, set: { other in
            if other != name, !place.swap(name, for: other) { cited = session.local?.page(other) }
        })) { ForEach(versions) { Text($0.title).tag($0.key) } }
    }

    private func archive() {
        // Its other one on this phone goes too, also when the pages of the service are shown.
        let name = name, joint = page.connection?.joint, current = joint ?? session.current
        var row = page.item
        if joint != nil { row.away = .own }
        let discarded = current?.discarding([row])
        Task {
            archiveProblem = await page.archive()
            guard archiveProblem == nil else { return }
            if let discarded, let current { place.offer(discarded, of: current, session) }
            if !place.close(name) { dismiss() }
        }
    }

    private var trashWords: String {
        guard let connection = page.connection else { return "" }
        var row = page.item
        row.shared = page.isShared
        if let joint = connection.joint {
            row.away = .own
            if joint.localID(of: row) != nil { row.away = .version }
        }
        return (connection.joint ?? connection).trashWords([row], syncs: session.librarySync?.isOn == true)
    }

    private func takeRoom(_ take: Bool) {
        guard let home else { return }
        if take { place.notesOwners[home] = own } else if place.notesOwners[home] == own { place.notesOwners[home] = nil }
    }

    /// Not the system's inspector, which stays on the screen when the window turns under it.
    private var textAndNotes: some View {
        HStack(spacing: 0) {
            content.frame(minWidth: beside?.start, maxWidth: beside?.start ?? .infinity)
                // Beside the notes the bar would show the text below it as a pale strip.
                .mask { Rectangle().ignoresSafeArea(edges: panel && roomy ? [.bottom, .horizontal] : .all) }
            if panel, roomy {
                Color.tone(.rule).frame(width: 1).ignoresSafeArea()
                if let beside { Color.clear.frame(width: beside.end - beside.start - 1) }
                NotesPanel(page: page) {}.frame(minWidth: 0, idealWidth: 340, maxWidth: beside == nil ? 340 : .infinity)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.widthToEdge } action: { width = $0 }
    }

    /// The fold between the text and its notes.
    private var beside: Fold? {
        guard panel, roomy, let fold = place.fold?.inView(width: width), fold.start > 1 else { return nil }
        return fold
    }

    @ViewBuilder private var content: some View {
        if page.document != nil {
            article
                .modifier(UndoBar(page: page, marking: marking))
                // Below the text, because reading goes on in the middle of it and a bar above would move the lines.
                .safeAreaInset(edge: .bottom, spacing: 0) { if let since = page.offlineSince { offline(since) } }
        } else if let problem = page.problem {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Note(text: problem, action: ("重试", { Task { await page.open() } }))
                    // Another text may lie on this phone.
                    versionMenu
                }
                .padding(21)
            }
        } else {
            ProgressView("正在读取…").frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder private var versionMenu: some View {
        if versions.count > 1 {
            Menu { versionPicker } label: {
                HStack(spacing: 4) { Text(versions.first { $0.key == name }?.title ?? "版本"); Image(systemName: "chevron.down").imageScale(.small).accessibilityHidden(true) }
                    .font(.footnote.weight(.semibold)).foregroundStyle(Color.tone(.accent)).padding(.horizontal, 14).frame(minHeight: 32).background(Color.chosen, in: Capsule())
                    .frame(minHeight: 44).contentShape(.rect)
            }
            .accessibilityHint("切换版本")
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
                Button("笔记", image: .notes) { panel.toggle() }.disabled(styling)
                Menu("更多", systemImage: "ellipsis.circle") {
                    // The one under the title is out of reach in the middle of a text.
                    if versions.count > 1 { versionPicker.pickerStyle(.inline) }
                    if page.sections.count > 1 { drafts.pickerStyle(.inline) }
                    if page.bilingual != nil { languages.pickerStyle(.inline) }
                    if outline.count > 1 {
                        Button("目录") { outlining = true }
                    }
                    if page.episodes != nil, !page.current.isEmpty { Button("追问…") { asking = true } }
                    Toggle("稍后再读", isOn: Binding(get: { state.later == true }, set: { page.set(.later, $0) }))
                    Toggle("已读", isOn: Binding(get: { state.read == true }, set: { page.set(.read, $0) }))
                    if page.item.kind == .doc { Button("附件") { listing = true } }
                    if let clipper = page.clipper, page.hasWebPictures { Button("存下网页里的图片") { Task { await clipper.fetchPictures(page.item.id) } } }
                    if page.canEdit {
                        Button("编辑标题和正文") { editor = page.editor() }
                        Button("移到废纸篓", role: .destructive) { archiving = true }
                    }
                    if let episodes = page.episodes { EpisodeActions(page: page, episodes: episodes, showWords: { (part, wording) = (nil, true) }, listen: { listening = true }, again: { rewriting = true }) }
                    if let original = page.original {
                        Link(page.item.kind == .job ? "在浏览器打开视频" : "在浏览器打开原网页", destination: original)
                        // The page itself and nothing of the text, which others may have shared with this person only.
                        ShareLink("分享原网页", item: original)
                    }
                }
                .disabled(styling)
            }
        }
    }

    private var article: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                heading.modifier(reports(-1)).id(-1)
                if page.current.isEmpty {
                    Note(text: "这份资料没有可读的文字。")
                }
                ForEach(rows) { row in
                    piece(row)
                        .background {
                            if !placed, row.id == page.placeID.map({ page.visible($0, in: language) }) {
                                Color.clear.onGeometryChange(for: CGFloat.self) { $0.frame(in: .scrollView).minY } action: { offset = $0 }
                                    .onDisappear { offset = nil }
                            }
                        }
                }
                Color.clear.frame(height: 1).id(-2).onAppear { ending = true }.onDisappear { ending = false }.accessibilityHidden(true)
                // The end of a summary is not the end of the article.
                if page.section == page.sections.last { ReadingEnd(page: page, openNotes: { panel = true }, ask: page.episodes == nil || page.current.isEmpty ? nil : { asking = true }).id(-3) }
            }
            .scrollTargetLayout()
            .frame(maxWidth: appearance.style.width)
            .padding(.horizontal, appearance.style.margin).padding(.bottom, 60)
            .frame(maxWidth: .infinity)
        }
        .scrollPosition(id: followed, anchor: .top)
        // Each draft is its own scroll view, so changing to the other one keeps both places.
        .id(page.section)
        .opacity(placed ? 1 : 0)
        .task(id: landing) { await land() }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { _ in stay() }
        // The page holds the top of a row. Inside of one that has many paragraphs it would slip.
        .onChange(of: look) { if let rest = position.rest, !rows.contains(where: { $0.id == rest }) { stay() } }
        .onChange(of: spoken) { stay() }
        // On its way to its place a page may pass the end.
        .onChange(of: placed && ending) { if $1 { page.reachedEnd() } }
        .task(id: page.document?.rev) { await page.loadPictures() }
    }

    /// Goes back to where the page rested, after everything on it has moved.
    private func stay() {
        guard position.landing?.section == page.section, let rest = position.rest else { return }
        // Blocks from far away pass by while the lines break anew.
        placed = false
        page.placeID = rest
        turns += 1
    }

    /// VoiceOver reads and marks one paragraph after the other, so there each stays a view of its own.
    private var rows: [ReadingRow] {
        let shown = page.current.lazy.filter { page.shows($0.id, in: language) }
        return spoken ? shown.map(ReadingRow.block) : ReadingRow.rows(shown, start: start) { language == .chinese ? page.bilingual?.body(of: $0) : nil }
    }

    @ViewBuilder private func piece(_ row: ReadingRow) -> some View {
        switch row {
        case .block(let block): piece(block).modifier(reports(block.id))
        case .run(let pieces): Run(pieces: pieces, page: page) { reports(row.id, $0) }
        }
    }

    @ViewBuilder private func piece(_ block: ArticleBlock) -> some View {
        if language == .chinese, let body = page.bilingual?.body(of: block) {
            // The translation alone is the text and no quote. Its highlights know it by the same path.
            VStack(alignment: .leading, spacing: 0) { ForEach(body) { BlockView(block: $0, page: page, path: [block.id]) } }
        } else { BlockView(block: block, page: page) }
    }

    private func offline(_ since: Date) -> some View {
        HStack(spacing: 12) {
            Text("连不上服务。这是\(since.formatted(.relative(presentation: .named)))存在这台设备上的版本。")
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            Button("重试") { Task { await page.open() } }.buttonStyle(RoomyButton()).fontWeight(.medium).disabled(page.loading)
        }
        .font(.callout).foregroundStyle(Color.tone(.warm))
        .padding(.horizontal, 21).padding(.vertical, 6)
        .background(Color.tone(.soft))
    }

    private var languages: some View {
        Picker("语言", selection: Binding(get: { language }, set: { (chosen, showsBoth) = ($0, false) })) { ForEach(Bilingual.Language.allCases, id: \.self) { Text($0.title).tag($0) } }
    }

    private var drafts: some View {
        Picker("稿件", selection: Binding(get: { page.section }, set: page.show)) {
            ForEach(page.sections, id: \.self) { Text($0.title(page.item.kind)).tag($0) }
        }
    }

    /// What makes the page go somewhere, as opposed to its own scrolling.
    private var landing: Landing { Landing(section: page.section, jumps: page.jumps, rev: page.document?.rev, turns: turns,
                                             language: page.bilingual == nil ? .both : language) }

    private struct Landing: Equatable {
        let section: ReadingSection
        let jumps: Int
        let rev: Int?
        let turns: Int
        let language: Bilingual.Language
    }

    /// Where the text stands. Nothing observes it: an update of the page for every paragraph that passes would hold
    /// the text at that paragraph and end the scrolling of a flick.
    private final class Position {
        /// The last place the page went to. What is seen before it goes to the next one says nothing.
        var landing: Landing?
        /// Only set while the page goes somewhere.
        var top: Int?
        /// The block the page last rested on. A new width moves the text before anyone hears of it, and the page with it.
        var rest: Int?
        var resting: Task<Void, Never>?
    }

    private var followed: Binding<Int?> {
        _ = moves
        let section = page.section
        // What the system writes here is not kept. It names the next block while the end of this one is still in view,
        // and the next update of the page would move the text there.
        return Binding { position.landing?.section == section ? position.top : nil } set: { _ in }
    }

    /// Keeps to itself where its texts begin. The page would draw every row again for each one that comes into view.
    private struct Run: View {
        let pieces: [ReadingRow.Piece]
        let page: ReaderPage
        let reports: ([(block: Int, top: CGFloat)]) -> FirstVisible
        @State private var tops = [CGFloat]()

        var body: some View {
            RunView(pieces: pieces, page: page) { tops = $0 }
                .modifier(reports(tops.count == pieces.count ? zip(pieces, tops).map { ($0.block, $1) } : []))
        }
    }

    private func reports(_ block: Int, _ parts: [(block: Int, top: CGFloat)] = []) -> FirstVisible {
        let landing = landing
        return FirstVisible(line: look.size * 1.5, block: block, parts: parts) { block in
            guard placed, position.landing == landing else { return }
            page.placeID = block
            position.resting?.cancel()
            position.resting = Task {
                guard (try? await Task.sleep(for: .milliseconds(300))) != nil else { return }
                position.rest = block
            }
        }
    }

    private func move(to block: Int?) {
        position.top = block
        moves += 1
    }

    /// Goes to the place of the page. A long text has only guessed heights where it was not shown yet, so one
    /// jump can miss by many screens. Each one measures more of the text; it is there once two agree.
    private func land() async {
        position.resting?.cancel()
        (position.landing, position.rest) = (landing, page.placeID)
        guard let place = page.placeID.map({ page.visible($0, in: language) }) else {
            move(to: nil)
            placed = true
            return
        }
        (placed, offset, start) = (false, nil, place)
        var last: CGFloat?
        for _ in 0..<12 {
            move(to: nil)
            guard (try? await Task.sleep(for: .milliseconds(30))) != nil else { return }
            move(to: place)
            guard (try? await Task.sleep(for: .milliseconds(60))) != nil else { return }
            if let offset, let last, abs(offset - last) < 1 { break }
            last = offset
        }
        // The text is there. Nothing holds it from now on.
        move(to: nil)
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
            // Wide spaces, as in Spark 1.0.
            Text(verbatim: page.facts.joined(separator: "　")).font(.meta).foregroundStyle(Color.tone(.muted))
            versionMenu
            if page.sections.count > 1 {
                drafts.pickerStyle(.segmented).controlSize(.large).fixedSize()
            }
            if page.bilingual != nil { languages.pickerStyle(.segmented).controlSize(.large).fixedSize() }
            if let origin = page.origin, !origin.sources.isEmpty || origin.previous != nil {
                Button(origin.sources.isEmpty ? "上一版" : "引用的原文 \(origin.sources.count) 处") { citing = true }.buttonStyle(RoomyButton()).font(.callout)
            }
            if page.canEdit, page.hasDraft { Note(text: "这篇有没保存的修改。", action: ("接着改", { editor = page.editor() })) }
            if let archiveProblem { Note(text: archiveProblem) }
            if page.lostQuote { Note(text: "原文已经改动，没有找到引用的那一段。") }
            if let problem = page.problem { Note(text: problem, action: ("重试", { Task { await page.open() } })) }
            if let clipper = page.clipper, let state = clipper.states[page.item.id] {
                switch state {
                case .reading: HStack(spacing: 10) { ProgressView(); Text("正在读取正文…") }.font(.callout).foregroundStyle(Color.tone(.muted))
                case .waiting: Note(text: SitePages.notice(for: page.original?.absoluteString) ?? (page.original == nil ? "还没有取出 PDF 里的文字。" : "连上网络后会读取网页正文。"),
                                    action: ("现在读取", { Task { await clipper.retry(page.item.id) } }))
                case .failed(let reason):
                    Note(text: reason, action: ("重新读取", { Task { await clipper.retry(page.item.id) } }))
                    if clipper.proof(for: page.original) != nil { Button("打开网页自己验证") { proving = true }.buttonStyle(RoomyButton()).font(.callout) }
                }
            }
            if let clipper = page.clipper {
                if clipper.fetching.contains(page.item.id) {
                    HStack(spacing: 10) { ProgressView(); Text("正在取图片…") }.font(.callout).foregroundStyle(Color.tone(.muted))
                } else if let note = clipper.notes[page.item.id] { Note(text: note, action: page.hasWebPictures ? ("再取一次", { Task { await clipper.fetchPictures(page.item.id) } }) : nil) }
            }
            if let episodes = page.episodes, page.document != nil { EpisodeBar(page: page, episodes: episodes) }
            if let problem = page.notesProblem { Note(text: problem) }
        }
        .foregroundStyle(Color.tone(.ink))
        .padding(.top, 16).padding(.bottom, 24)
    }
}

/// The passages a report quotes, by the numbers in its text.
private struct OriginView: View {
    let page: ReaderPage
    let open: (ReaderPage) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(Array((page.origin?.sources ?? []).enumerated()), id: \.offset) { index, source in
                    Button { if let page = page.page(of: source) { open(page) } } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text("\(index + 1)").monospacedDigit().foregroundStyle(Color.tone(.muted))
                            VStack(alignment: .leading, spacing: 5) {
                                if let title = source.title { Text(verbatim: title).font(.rowTitle).foregroundStyle(Color.tone(.ink)) }
                                if let quote = source.quote { Text(verbatim: ArticleText.plain(quote)).lineLimit(4).foregroundStyle(Color.tone(.muted)) }
                                if let state = words(source.state) { Text(state).font(.meta).foregroundStyle(Color.tone(.warm)) }
                            }
                        }
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
                    }
                    .buttonStyle(.plain).disabled(source.id == nil)
                    .plainRow()
                }
                if let previous = page.origin?.previous, !previous.isEmpty {
                    Button("看上一版报告") { if let page = page.previousEdition() { open(page) } }.buttonStyle(RoomyButton()).plainRow()
                }
            }
            .listStyle(.plain).scrollContentBackground(.hidden).background(Color.tone(.paper))
            .smallTitle("引用的原文")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }

    private func words(_ state: ReportOrigin.Source.State) -> String? {
        switch state {
        case .current, .moved: nil
        case .changed: "这一段后来改过，点开看现在的全文。"
        case .unavailable: "你现在看不到这篇原文。"
        }
    }
}

/// Tells when a block becomes the first one that can be read. The position of the scroll view already names the next
/// block when half of this one is gone, and a page that went there would lose the lines that were still in view.
fileprivate struct FirstVisible: ViewModifier {
    let line: Double
    let block: Int
    /// The blocks inside a row that has several, and how far below its top they begin.
    let parts: [(block: Int, top: CGFloat)]
    let action: (Int) -> Void

    func body(content: Content) -> some View {
        content.onGeometryChange(for: Int?.self) { [line, block, parts] in
            let frame = $0.frame(in: .scrollView)
            guard frame.minY <= line && frame.maxY > line || abs(frame.minY) <= 1 else { return nil }
            return parts.last { frame.minY + $0.top <= line }?.block ?? block
        } action: { if let block = $0 { action(block) } }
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
            .smallTitle("脚注 \(label)")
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

/// The headings of the text, with the one the person reads.
private struct OutlineView: View {
    let page: ReaderPage
    let language: Bilingual.Language
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let outline = page.outline, top = outline.map(\.level).min() ?? 1, here = page.currentHeading
        NavigationStack {
            ScrollViewReader { reader in
                List(outline) { heading in
                    Button {
                        page.go(to: page.section, block: page.visible(heading.id, in: language))
                        dismiss()
                    } label: {
                        Text(verbatim: heading.title).font(.rowTitle).fontWeight(heading.id == here ? .bold : nil)
                            .foregroundStyle(Color.tone(heading.id == here ? .accent : .ink)).multilineTextAlignment(.leading)
                            .padding(.leading, CGFloat(min(3, heading.level - top)) * 16)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityAddTraits(heading.id == here ? .isSelected : []).plainRow()
                }
                .listStyle(.plain).scrollContentBackground(.hidden).background(Color.tone(.paper))
                .onAppear { if let here { reader.scrollTo(here, anchor: .center) } }
            }
            .smallTitle("目录")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
    }
}

/// Shows what other devices change: when the app comes back, and then from time to time while the article is in front.
private struct Followed: ViewModifier {
    let page: ReaderPage
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        let isInFront = phase == .active && page.document != nil
        content
            .onChange(of: phase) { if phase == .active { Task { await page.open() } } }
            // It ends when the article or the app leaves the screen.
            .task(id: isInFront) { if isInFront { await page.connection?.sync.watch(page) } }
    }
}

/// Tells the page where the cursor stands, so that no other device changes these words meanwhile.
struct Written: ViewModifier {
    let page: ReaderPage
    let isWriting: Bool
    /// One editor may open while another still closes.
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content.onChange(of: isWriting, initial: true) { page.setWriting($1, in: id) }.onDisappear { page.setWriting(false, in: id) }
    }
}
