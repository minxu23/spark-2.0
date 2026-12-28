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
    @State private var start: ReaderPage.Stand?
    /// What stands at the top once the page is there, by its name in the scroll view.
    @State private var aim: Int?
    @State private var anchor = UnitPoint.top
    /// The person opened the summary, or something inside of it was asked for.
    @State private var unfolded = false
    @State private var showingDetails = false
    @State private var column = 0.0
    @State private var whereabouts = Whereabouts()
    @State private var kin = [Kin]()
    @State private var visiting: OriginalView.Address?
    @State private var tagging = false
    @Environment(\.accessibilityVoiceOverEnabled) private var spoken
    @State private var marking = Marking()
    @State private var panel = false
    @State private var own = UUID()
    @State private var width: CGFloat = 0
    /// The tab this article was opened on.
    @State private var home: Place.Tab?
    @State private var styling = false
    @State private var listing = false
    /// What was said stands in the place of the edited text.
    @State private var saying = false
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
    private var roomy: Bool { place.roomy || hasSide }
    /// A column on the right for the chapters, and for the notes while they are asked for.
    private var hasSide: Bool { place.column && width >= Place.columnWindow && page.document != nil }
    private var showsSide: Bool { hasSide && place.showsColumn }
    private var sideWidth: Double { min(284, max(248, width * 0.22)) }

    private var look: Look {
        let style = appearance.style
        return Look(style: style, size: style.size * percent / 100, dark: style.sheet.scheme(system) == .dark,
                    palette: appearance.palette, fonts: FontShelf.shared.version, bold: weight == .bold)
    }

    private var paper: Color { appearance.style.sheet.color ?? Color.tone(.paper) }

    var body: some View {
        sheets
            .sheet(item: $editor) { editor in
                EditorView(editor: editor) { key in
                    // A copy opens on top of the article it came from.
                    if key != page.item.key { cited = page.sibling(key) }
                }
            }
            // A search found something beside the text.
            .onChange(of: page.aside, initial: true) {
                switch page.aside {
                case .notes: showNotes()
                case .words(let place): (part, saying) = (place, true)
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
            // Only somebody who asked for a place in the text leaves what was said. A new text does not.
            .onChange(of: page.jumps) { saying = false }
            .sheet(isPresented: $outlining) {
                ContentsView(page: page, chapters: page.chapters(in: language), whereabouts: whereabouts, hasRelated: !kin.isEmpty, go: go) { showNotes() }
            }
            .task(id: [page.document?.rev, page.offlineSince == nil ? 0 : 1]) {
                // Without the service there are none to be had. Those that are here stay.
                guard page.document != nil, let lists, kin.isEmpty || page.offlineSince == nil else { return }
                let found = await lists.related(to: page)
                if !Task.isCancelled { kin = found }
            }
            .persistentSystemOverlays(.hidden)
            .sheet(isPresented: $tagging) { if let connection = page.library { TagSheet(connection: connection, article: page.item.key) } }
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
                FootnoteView(label: footnote.label, text: page.footnote(footnote.label, in: footnote.section))
            }
            .fullScreenCover(item: $marking.file) { FileCover(page: page, name: $0.name) }
            .modifier(GathersResearch(page: page, marking: marking))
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

    // The compiler cannot follow all of it at once.
    private var sheets: some View {
        dressed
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
            .fullScreenCover(item: $visiting) {
                // It stands outside of what hands these on to the text.
                OriginalView(item: page.item, address: $0).environment(\.look, look).environment(\.colorScheme, appearance.style.sheet.scheme(system))
            }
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
    }

    private var dressed: some View {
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
    }

    /// Its name in the lists that are on the screen.
    private var name: ShelfItem.Key { session.current?.name(of: page) ?? page.item.key }

    /// This phone and the service have different texts of it.
    private var versions: [Connection.Version] { session.current?.isLocal == true ? session.local?.versions(of: name) ?? [] : [] }

    private func turn(to other: ShelfItem.Key) {
        if other != name, !place.swap(name, for: other) { cited = session.local?.page(other) }
    }

    /// The lists that the article was opened from.
    private var lists: Connection? { page.connection.map { $0.joint ?? $0 } }

    private var hasSaid: Bool { page.episodes?.offers[page.item.id]?.hasWords == true }

    /// What the capsule above offers. A paper has its PDF, an episode what was said in it.
    private var texts: [[VersionCapsule.Entry]] {
        var own = [VersionCapsule.Entry]()
        if page.document != nil {
            if hasSaid || saying {
                own = [.init(title: page.item.kind == .job || page.summary != nil ? "整理稿" : "正文", isChosen: !saying) { saying = false }, .init(title: "文字记录", isChosen: saying) { (part, saying) = (nil, true) }]
            } else if let paper = page.paper {
                let isSummary = whereabouts.isSummary
                own = (page.summary == nil ? [] : [.init(title: "导读", isChosen: isSummary) { unfolded = true; go(.summary) }])
                    + [.init(title: "原文", isChosen: !isSummary) { go(.text) }, .init(title: "PDF", isChosen: false) { marking.file = .init(name: paper) }]
            }
        }
        let versions = versions
        return [own, versions.count > 1 ? versions.map { one in .init(title: one.title, isChosen: one.key == name) { turn(to: one.key) } } : []]
    }

    private func archive() {
        // Its other one on this phone goes too, also when the pages of the service are shown.
        let name = name, current = page.connection?.joint ?? page.connection, discarded = current?.discarding([page.leaving])
        Task {
            archiveProblem = await page.archive()
            guard archiveProblem == nil else { return }
            if let discarded, let current { place.offer(discarded, of: current, session) }
            if !place.close(name) { dismiss() }
        }
    }

    private var trashWords: String {
        guard let connection = page.connection else { return "" }
        return (connection.joint ?? connection).trashWords([page.leaving], syncs: session.librarySync?.isOn == true)
    }

    /// Brings the column back where the notes would stand in it.
    private func showNotes() { (panel, place.columnHidden) = (true, false) }

    private func toggleContents() {
        if !hasSide { outlining = true } else if panel { (panel, place.columnHidden) = (false, false) } else { place.columnHidden.toggle() }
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
                .mask { Rectangle().ignoresSafeArea(edges: showsBeside ? [.bottom, .horizontal] : .all) }
            if showsBeside {
                Color.tone(.rule).frame(width: 1).ignoresSafeArea()
                if let beside { Color.clear.frame(width: beside.end - beside.start - 1) }
                Group {
                    if panel {
                        NotesPanel(page: page) {}
                    } else {
                        ContentsView(page: page, chapters: page.chapters(in: language), whereabouts: whereabouts, hasRelated: !kin.isEmpty, go: go, openNotes: { showNotes() }, isBeside: true)
                    }
                }
                .frame(minWidth: 0, idealWidth: hasSide ? sideWidth : 340, maxWidth: beside == nil ? (hasSide ? sideWidth : 340) : .infinity)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.widthToEdge } action: { width = $0 }
    }

    private var showsBeside: Bool { hasSide ? showsSide : panel && roomy }

    /// The fold between the text and what stands beside it.
    private var beside: Fold? {
        guard showsBeside, let fold = place.fold?.inView(width: width), fold.start > 1 else { return nil }
        return fold
    }

    @ViewBuilder private var content: some View {
        if page.document != nil {
            Group {
                if saying, let episodes = page.episodes { WordsOfEpisode(id: page.item.id, episodes: episodes, original: page.original, start: part, paper: paper).id(part) } else { article }
            }
            .modifier(UndoBar(page: page, marking: marking))
            // Below the text, because reading goes on in the middle of it and a bar above would move the lines.
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    if let since = page.offlineSince { offline(since) }
                    ReaderTools(page: page, whereabouts: saying ? nil : whereabouts, style: { styling = true }, contents: toggleContents).disabled(styling)
                }
                .background { LinearGradient(colors: [paper.opacity(0), paper], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.45)).ignoresSafeArea().allowsHitTesting(false) }
            }
        } else if let problem = page.problem {
            // Another text may lie on this phone. The capsule above leads there.
            ScrollView { Note(text: problem, action: ("重试", { Task { await page.open() } })).padding(21) }
        } else {
            ProgressView("正在读取…").frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ToolbarContentBuilder private var tools: some ToolbarContent {
        // An article with versions has their capsule there, and its languages are in the menu.
        // Not from `texts`, which reads where the person is, so that every new chapter would draw the page again.
        let languageInBar = page.document != nil && !saying && !hasSaid && page.paper == nil && versions.count < 2 && page.bilingual(in: page.text) != nil
        ToolbarItem(placement: .principal) {
            Group {
                if languageInBar { LanguageCapsule(choice: languageChoice) } else { VersionCapsule { texts } }
            }
            .disabled(styling)
        }
        if page.document != nil {
            let state = page.state
            ToolbarItemGroup(placement: .topBarTrailing) {
                // Beside the text there is room for them. On a phone they are in the menu.
                if roomy { Button("笔记", image: .notes) { if hasSide, place.columnHidden { (place.columnHidden, panel) = (false, true) } else { panel.toggle() } }.disabled(styling) }
                Menu("更多", systemImage: "ellipsis.circle") {
                    if page.bilingual(in: page.text) != nil, !saying, !languageInBar { languages.pickerStyle(.inline) }
                    if !roomy { Button("笔记") { showNotes() } }
                    if page.canTag { Button("标签") { tagging = true } }
                    if canAsk { Button("追问…") { asking = true } }
                    Toggle("稍后再读", isOn: Binding(get: { state.later == true }, set: { page.set(.later, $0) }))
                    Toggle("已读", isOn: Binding(get: { state.read == true }, set: { page.set(.read, $0) }))
                    if page.item.kind == .doc { Button("附件") { listing = true } }
                    if let clipper = page.clipper, page.hasWebPictures { Button("存下网页里的图片") { Task { await clipper.fetchPictures(page.item.id) } } }
                    if page.canEdit {
                        Button("编辑标题和正文") { editor = page.editor() }
                        Button("移到废纸篓", role: .destructive) { archiving = true }
                    }
                    if let episodes = page.episodes { EpisodeActions(page: page, episodes: episodes, listen: { listening = true }, again: { rewriting = true }) }
                    if let original = page.original {
                        if page.item.kind == .doc, let address = OriginalView.Address(original) { Button("原网页") { visiting = address } } else {
                            Link(page.item.kind == .job || Clipper.isVideo(original) ? "在浏览器打开视频" : "在浏览器打开原网页", destination: original)
                        }
                        // The page itself and nothing of the text, which others may have shared with this person only.
                        ShareLink("分享原网页", item: original)
                    }
                }
                .disabled(styling)
            }
        }
    }

    private var canAsk: Bool { page.episodes != nil && !page.current.isEmpty }

    /// Names in the scroll view of what is no block of the text.
    private enum Mark { static let head = -1, last = -2, end = -3, bar = -4, related = -5, line = -6, summary = -100 }

    /// A summary of its own counts its blocks from the beginning, as the text does.
    private func key(_ block: Int, in section: ReadingSection) -> Int { section == page.text ? block : Mark.summary - block }

    /// Nil without a summary. False for one that is so short that it always stands there whole.
    private var folds: Bool? {
        guard let summary = page.summary else { return nil }
        // Every row of the summary asks, and to measure it takes a while.
        let asked = Position.Measure(summary: summary, look: look, width: column)
        if let known = position.isShort, known.of == asked { return !known.isShort }
        let isShort = look.isShort(summary, width: column)
        position.isShort = (asked, isShort)
        return !isShort
    }

    private var article: some View {
        let summary = page.summary, folds = folds == true
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
                heading.modifier(reports(nil, as: .head)).id(Mark.head)
                if let summary {
                    Color.clear.frame(height: 1).modifier(measured(Mark.bar)).id(Mark.bar).accessibilityHidden(true)
                    if folds, unfolded {
                        // The line stays at the top for as long as the summary passes under it.
                        Section { lines(asSummary: true) } header: { SummaryBar(isOpen: true, paper: paper, turn: fold) }
                    } else if folds {
                        SummaryBar(isOpen: false, paper: paper) { unfolded = true }
                        FoldedSummary(summary: summary) { unfolded = true }.modifier(reports(nil, as: .head))
                    } else {
                        SummaryBar(isOpen: nil, paper: paper) {}
                        lines(asSummary: true)
                    }
                    Color.tone(.rule).frame(height: 1).padding(.top, folds && !unfolded ? 22 : 4).padding(.bottom, textGap).modifier(measured(Mark.line)).id(Mark.line).accessibilityHidden(true)
                }
                if page.sections.isEmpty { Note(text: "这份资料没有可读的文字。") }
                if let details = talkDetails {
                    VStack(alignment: .leading, spacing: 6) {
                        if !details.caption.isEmpty {
                            Text(details.caption).font(.subheadline).foregroundStyle(Color.tone(.muted)).lineLimit(showingDetails ? nil : 2)
                        }
                        HStack {
                            if let video = details.video { Link("播放原视频", destination: video) }
                            Spacer()
                            Button(showingDetails ? "收起资料" : "展开资料") { showingDetails.toggle() }
                        }.font(.callout).frame(minHeight: 44)
                    }
                }
                lines(asSummary: false)
                Color.clear.frame(height: 1).id(Mark.last).onAppear { ending = true }.onDisappear { ending = false }.accessibilityHidden(true)
                    .onGeometryChange(for: Bool.self) { $0.frame(in: .scrollView).minY < ($0.bounds(of: .scrollView)?.height ?? 0) / 2 } action: { whereabouts.isAtEnd = $0 }
                ReadingEnd(page: page, openNotes: { showNotes() }, openTags: { tagging = true }, ask: canAsk ? { asking = true } : nil).modifier(reports(nil, as: .end, mark: Mark.end)).modifier(measured(Mark.end)).id(Mark.end)
                if !kin.isEmpty { RelatedRows(kin: kin) { cited = lists?.page($0) }.modifier(reports(nil, as: .end, mark: Mark.related)).modifier(measured(Mark.related)).id(Mark.related) }
                PageEnd { position.end = $0 }.frame(height: 60).accessibilityHidden(true)
            }
            .scrollTargetLayout()
            .frame(maxWidth: appearance.style.width)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { column = $0 }
            .padding(.horizontal, appearance.style.margin)
            .frame(maxWidth: .infinity)
        }
        .scrollPosition(id: followed, anchor: anchor)
        .opacity(placed ? 1 : 0)
        .task(id: landing) { await land() }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            // The first one of a page that comes back from the transcript is no new one.
            let isNew = position.width != 0 && position.width != width
            position.width = width
            if isNew { stay() }
        }
        // The page holds the top of a row. Inside of one that has many paragraphs it would slip.
        .onChange(of: look) { if position.rested, let rest = position.rest, !rows(asSummary: page.isSummary(rest.block, in: rest.section)).contains(where: { $0.id == rest.block }) { stay() } }
        .onChange(of: spoken) { stay() }
        // On its way to its place a page may pass the end. Who only jumped there has not read what is above.
        .onChange(of: placed && ending) { if $1 { if !position.skipped { page.reachedEnd() } } else if placed, !whereabouts.isAtEnd { position.skipped = false } }
        .task(id: page.document?.rev) { await page.loadPictures() }
    }

    private func fold() {
        // The page would stand somewhere in the text when the summary above it is gone.
        // Lines of the summary may still tell where they are while they leave.
        (position.target, position.landing) = (Mark.bar, nil)
        // On its way a page may pass the end.
        (placed, unfolded) = (false, false)
        page.stands(at: nil)
        turns += 1
    }

    private func go(_ goal: ContentsView.Goal) {
        saying = false
        position.target = switch goal { case .summary: Mark.bar; case .text: page.summary == nil ? Mark.head : Mark.line; case .end: Mark.end; case .related: Mark.related }
        turns += 1
    }

    /// Goes back to where the page rested, after everything on it has moved.
    private func stay() {
        guard position.rested else { return }
        // Blocks from far away pass by while the lines break anew.
        placed = false
        page.stands(at: position.rest)
        position.again = position.rest
        turns += 1
    }

    private var talkDetails: TalkDetails? {
        guard page.item.category == "会议",
              let details = TalkDetails(page.shown(asSummary: false, in: language)),
              !details.ids.contains(where: { !page.highlights(at: [$0], in: page.text).isEmpty }),
              !details.ids.contains(start?.block ?? -1) else { return nil }
        return details
    }

    /// VoiceOver reads and marks one paragraph after the other, so there each stays a view of its own.
    private func rows(asSummary: Bool) -> [ReadingRow] {
        let both = page.bilingual(in: section(asSummary))
        var shown = page.shown(asSummary: asSummary, in: language)
        if !asSummary {
            if !showingDetails, let details = talkDetails { shown.removeAll { details.ids.contains($0.id) } }
            if page.clipper?.states[page.item.id] != nil {
                shown.removeAll { if case .paragraph(let text) = $0.kind { return text == LocalLibrary.placeholder }; return false }
            }
        }
        return spoken ? shown.map(ReadingRow.block) : ReadingRow.rows(shown, start: start?.section == section(asSummary) ? start?.block : nil) { language == .chinese ? both?.body(of: $0) : nil }
    }

    private func section(_ asSummary: Bool) -> ReadingSection { asSummary ? page.summary?.section ?? page.text : page.text }

    private struct Line: Identifiable {
        let id: Int
        let row: ReadingRow
    }

    private func lines(asSummary: Bool) -> some View {
        let section = section(asSummary)
        return ForEach(rows(asSummary: asSummary).map { Line(id: key($0.id, in: section), row: $0) }) { line in
            piece(line.row, section, asSummary).modifier(measured(line.id))
        }
    }

    /// Tells how far from the top this stands while the page is on its way to it, and how much room it leaves on the screen.
    private func measured(_ key: Int) -> Measured { Measured(isAim: !placed && aim == key) { (offset, position.room) = ($0?.top, $0?.room ?? 0) } }

    private struct Measured: ViewModifier {
        nonisolated struct Place: Equatable { let top, room: CGFloat }
        let isAim: Bool
        let tell: (Place?) -> Void

        func body(content: Content) -> some View {
            content.background {
                if isAim { Color.clear.onGeometryChange(for: Place.self) { Place(top: $0.frame(in: .scrollView).minY, room: ($0.bounds(of: .scrollView)?.height ?? 0) - $0.size.height) } action: { tell($0) }.onDisappear { tell(nil) } }
            }
        }
    }

    @ViewBuilder private func piece(_ row: ReadingRow, _ section: ReadingSection, _ asSummary: Bool) -> some View {
        switch row {
        case .block(let block): piece(block, section).modifier(reports(.init(section, block.id), as: asSummary ? .summary : .text(block.id)))
        case .run(let pieces): Run(pieces: pieces, page: page, section: section) { reports(.init(section, row.id), as: asSummary ? .summary : .text(row.id), $0) }
        }
    }

    @ViewBuilder private func piece(_ block: ArticleBlock, _ section: ReadingSection) -> some View {
        if language == .chinese, let body = page.bilingual(in: section)?.body(of: block) {
            // The translation alone is the text and no quote. Its highlights know it by the same path.
            VStack(alignment: .leading, spacing: 0) { ForEach(body) { BlockView(block: $0, page: page, section: section, path: [block.id]) } }
        } else { BlockView(block: block, page: page, section: section) }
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

    private var languageChoice: Binding<Bilingual.Language> { Binding(get: { language }, set: { (chosen, showsBoth) = ($0, false) }) }

    private var languages: some View {
        Picker("语言", selection: languageChoice) { ForEach(Bilingual.Language.allCases, id: \.self) { Text($0.title).tag($0) } }
    }

    /// What makes the page go somewhere, as opposed to its own scrolling.
    private var landing: Landing { Landing(jumps: page.jumps, rev: page.document?.rev, turns: turns, language: page.bilingual(in: page.text) == nil ? .both : language) }

    private struct Landing: Equatable {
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
        /// Where the page last rested. A new width moves the text before anyone hears of it, and the page with it.
        var rest: ReaderPage.Stand?
        var rested = false
        /// Something other than a block of the text that was asked for.
        var target: Int?
        /// The same place once more, also one that the page does not keep.
        var again: ReaderPage.Stand?
        /// What stands at the top when that is below the text.
        var below: Int?
        var width: CGFloat = 0
        struct Measure: Equatable { let summary: ArticleSummary, look: Look, width: CGFloat }
        var isShort: (of: Measure, isShort: Bool)?
        /// What the screen has beside the height of the block that the page is going to.
        var room: CGFloat = 0
        /// Only there while the end of the page is near the screen.
        weak var end: UIView?
        /// The page went to its end at once.
        var skipped = false
        var resting: Task<Void, Never>?
    }

    private var followed: Binding<Int?> {
        _ = moves
        // What the system writes here is not kept. It names the next block while the end of this one is still in view,
        // and the next update of the page would move the text there.
        return Binding { position.top } set: { _ in }
    }

    /// Keeps to itself where its texts begin. The page would draw every row again for each one that comes into view.
    private struct Run: View {
        let pieces: [ReadingRow.Piece]
        let page: ReaderPage
        let section: ReadingSection
        let reports: ([(block: Int, top: CGFloat)]) -> FirstVisible
        @State private var tops = [CGFloat]()

        var body: some View {
            RunView(pieces: pieces, page: page, section: section) { tops = $0 }
                .modifier(reports(tops.count == pieces.count ? zip(pieces, tops).map { ($0.block, $1) } : []))
        }
    }

    private func reports(_ stand: ReaderPage.Stand?, as part: Whereabouts.Part, _ parts: [(block: Int, top: CGFloat)] = [], mark: Int? = nil) -> FirstVisible {
        let landing = landing, isSummary = if case .summary = part { true } else { false }
        // The line that folds the summary covers what is under it.
        return FirstVisible(cover: isSummary && folds == true ? SummaryBar.height : 0, line: look.size * 1.5, block: stand?.block ?? 0, parts: parts) { block in
            guard placed, position.landing == landing else { return }
            let new = stand.map { ReaderPage.Stand($0.section, block) }
            if case .text = part { whereabouts.move(to: .text(block)) } else { whereabouts.move(to: part) }
            position.below = mark
            // The page comes back to it, but keeps the place in the text.
            if case .end = part { return }
            page.stands(at: new)
            position.resting?.cancel()
            position.resting = Task {
                guard (try? await Task.sleep(for: .milliseconds(300))) != nil else { return }
                (position.rest, position.rested) = (new, true)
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
        whereabouts.chapters = page.chapters(in: language)
        let goal = page.takeGoal(), target = position.target ?? (goal == nil ? position.below : nil), stand = goal ?? (target == nil ? position.again ?? page.stand : nil)
        let isEnd = target == Mark.end || target == Mark.related
        // Who jumped to the end has still not read what is above when only the width changes there.
        (position.target, position.again, position.landing, position.skipped) = (nil, nil, landing, isEnd || position.skipped && ending)
        defer { if placed, !isEnd, !ending { position.skipped = false } }
        // Until something else is seen at the top. A page that comes back from another one lands here again.
        position.below = isEnd ? target : nil
        if !isEnd { whereabouts.isAtEnd = false }
        if !isEnd { (position.rest, position.rested) = (stand, true) }
        var aimed = target, part = target == Mark.bar && unfolded ? Whereabouts.Part.summary : target == Mark.end || target == Mark.related ? .end : .head, isCovered = false
        if let stand {
            let isSummary = page.isSummary(stand.block, in: stand.section)
            // What is asked for may be left out here, such as the name of a part.
            let block = page.bilingual(in: stand.section)?.visible(stand.block, in: language) ?? stand.block, shown = page.shown(asSummary: isSummary, in: language)
            if let found = shown.first(where: { $0.id >= block }) ?? shown.last {
                aimed = key(found.id, in: stand.section)
                part = isSummary ? .summary : .text(found.id)
                start = .init(stand.section, found.id)
                if isSummary, folds == true || column == 0 { (unfolded, isCovered) = (true, true) }
            }
        }
        defer { whereabouts.move(to: part) }
        guard let goal = aimed else {
            move(to: nil)
            placed = true
            return
        }
        (placed, offset, aim, anchor) = (false, nil, goal, .top)
        var last: CGFloat?
        for _ in 0..<12 {
            move(to: nil)
            guard (try? await Task.sleep(for: .milliseconds(30))) != nil else { return }
            move(to: goal)
            guard (try? await Task.sleep(for: .milliseconds(60))) != nil else { return }
            if let offset, let last, abs(offset - last) < 1 { break }
            last = offset
        }
        if isCovered, abs(position.room) > 1 {
            // Below the line that covers the top of the summary.
            anchor = UnitPoint(x: 0.5, y: SummaryBar.height / position.room)
            move(to: nil)
            guard (try? await Task.sleep(for: .milliseconds(30))) != nil else { return }
            move(to: goal)
            guard (try? await Task.sleep(for: .milliseconds(60))) != nil else { return }
        }
        // The text is there. Nothing holds it from now on.
        move(to: nil)
        if let end = position.end {
            // The system leaves out what the tools cover at the bottom. It would go further than a finger can,
            // and the first touch would throw the page back.
            guard (try? await Task.sleep(for: .milliseconds(60))) != nil else { return }
            PageEnd.settle(end)
        }
        placed = true
    }

    /// Below the line above the text. A heading brings its own.
    private var textGap: Double {
        if case .heading? = page.shown(asSummary: false, in: language).first?.kind { return 0 }
        return 20
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 0) {
            ArticleTitle(text: page.document?.title ?? page.item.title)
            // One line, whatever the text says about itself at its start.
            Text(simplified: page.line.joined(separator: "，")).font(.meta).foregroundStyle(Color.tone(.muted)).padding(.top, 10).padding(.bottom, 4)
            Group {
                if let origin = page.origin, !origin.sources.isEmpty || origin.previous != nil {
                    Button(origin.sources.isEmpty ? "上一版" : "引用的原文\(origin.sources.count)处") { citing = true }.buttonStyle(RoomyButton()).font(.callout)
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
                if let problem = page.notesProblem { Note(text: problem) }
            }
            .padding(.top, 12)
            if let episodes = page.episodes, page.document != nil { EpisodeBar(page: page, episodes: episodes) }
        }
        .foregroundStyle(Color.tone(.ink)).frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 24).padding(.bottom, 24)
        .overlay(alignment: .bottom) { Color.tone(.rule).frame(height: 1) }
        .padding(.bottom, page.summary == nil ? textGap : 4)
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
    /// How much of the top a line covers that stays there.
    let cover: Double
    let line: Double
    let block: Int
    /// The blocks inside a row that has several, and how far below its top they begin.
    let parts: [(block: Int, top: CGFloat)]
    let action: (Int) -> Void

    func body(content: Content) -> some View {
        content.onGeometryChange(for: Int?.self) { [cover, line = line + cover, block, parts] in
            let frame = $0.frame(in: .scrollView)
            guard frame.minY <= line && frame.maxY > line || abs(frame.minY - cover) <= 1 else { return nil }
            return parts.last { frame.minY + $0.top <= line }?.block ?? block
        } action: { if let block = $0 { action(block) } }
    }
}

/// The empty space below the last of the page. It knows the scroll view that SwiftUI made.
private struct PageEnd: UIViewRepresentable {
    let tell: (UIView) -> Void

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        tell(view)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {}

    /// Takes a page back that stands beyond its last line.
    static func settle(_ end: UIView) {
        guard let scroll = sequence(first: end, next: \.superview).lazy.compactMap({ $0 as? UIScrollView }).first else { return }
        let last = max(-scroll.adjustedContentInset.top, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
        if scroll.contentOffset.y > last { scroll.contentOffset.y = last }
    }
}

struct FootnoteView: View {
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
            .smallTitle("脚注\(label)")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
        .presentationDetents([.medium])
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
