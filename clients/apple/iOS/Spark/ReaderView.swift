import PDFKit
import SparkCore
import SparkMobile
import SwiftUI

/// A queue passes navigation only. The active route owns its document and reading position.
struct FocusSequence {
    let index: Int
    let count: Int
    let move: (Int) -> Void
}

struct ReaderView: View {
    let page: ReaderPage
    var openPDF = false
    var columnRoot = false
    var sequence: FocusSequence? = nil

    var body: some View {
        ReadingRoute(initial: page, openPDF: openPDF, columnRoot: columnRoot, sequence: sequence).id(page)
    }
}

/// Switching between episodes replaces the article in place. Only the series search survives it.
private struct ReadingRoute: View {
    let initial: ReaderPage
    let openPDF: Bool
    let columnRoot: Bool
    let sequence: FocusSequence?
    @State private var localFocus = false
    @State private var replacement: ReaderPage?
    @State private var query = ""

    var body: some View {
        let shown = replacement ?? initial
        ReadingScreen(page: shown, columnRoot: columnRoot, openPDF: openPDF && replacement == nil, query: $query, sequence: sequence, replace: { replacement = $0 }, localFocus: $localFocus)
            .id(shown)
            // A search or handoff can target the original destination again without changing its key.
            .onChange(of: initial.jumps) { if replacement != nil && initial.isAsked { replacement = nil } }
            .onChange(of: initial.aside) { if $1 != nil { replacement = nil } }
    }
}

/// Give the modifier groups independent SwiftUI evaluations. Constructing the entire
/// reader in one pass exhausted the main-thread stack on a physical iPad.
private struct ReaderLayer: View {
    let render: () -> AnyView

    init<Content: View>(@ViewBuilder _ content: @escaping () -> Content) {
        render = { AnyView(content()) }
    }

    var body: some View { render() }
}

private struct ReadingScreen: View {
    let page: ReaderPage
    let columnRoot: Bool
    let openPDF: Bool
    @Binding var query: String
    let sequence: FocusSequence?
    let replace: (ReaderPage) -> Void
    @Binding var localFocus: Bool
    private var focused: Bool { localFocus || sequence != nil }
    private var returnsToArticle: Bool { localFocus && sequence == nil }
    private var backLabel: String { returnsToArticle ? label("退出专注", "Exit focus") : (ownerTab ?? place.tab).name }

    private func setFocus(_ value: Bool) {
        chrome.readerPanelOpen = false
        localFocus = value
        if focused { chrome.focusedReaders.insert(readerID) }
        else { chrome.focusedReaders.remove(readerID) }
    }
    @State private var requestedPDF = false
    @State private var pdfPages: Int?
    @State private var checkedAccess = false
    @State private var offersReady = false
    @State private var delayedOffer = false
    @State private var offersRevision: Int?
    @State private var pdf = false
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
    @State private var episodeSummary = false
    @State private var showingDetails = false
    @State private var column = 0.0
    @State private var whereabouts = Whereabouts()
    @State private var kin = [Kin]()
    @State private var visiting: OriginalView.Address?
    @State private var tagging = false
    @Environment(\.accessibilityVoiceOverEnabled) private var spoken
    @State private var marking = Marking()
    @Environment(SparkChrome.self) private var chrome
    @Environment(\.sparkMargin) private var shelfMargin
    @Environment(\.sparkForm) private var form
    @ReadingLanguage private var label
    @State private var frame = CGRect.zero
    @State private var active = false
    @State private var readerID = UUID()
    @State private var returnToColumn = ColumnReturn()
    @State private var ownerTab: Place.Tab?
    @State private var tab: ReadingPanelTab?
    private struct Citation: Identifiable {
        let id = UUID()
        let revision: Int
        let section: ReadingSection
        let paragraph: Int
        let block: Int
    }
    @State private var citation: Citation?
    @State private var transcript = false
    @State private var transcriptPassage: ReaderPage.Stand?
    @State private var subscriptions = false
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

    private var layout: ReadingPaneLayout { ReadingPaneLayout(form: form, frame: frame, fold: place.fold) }
    private var startsOnPDF: Bool { openPDF && page.item.kind == .doc && (!requestedPDF || pdf) }
    private var panel: Bool { chrome.readerPanelOpen && page.document != nil && !page.isOver && !startsOnPDF }
    private var drawer: Bool { panel && !layout.inline && frame.width > 0 && active }

    private var margin: CGFloat {
        guard form == .pad, frame.width > 0, page.document != nil else { return shelfMargin }
        let rail = panel && layout.inline ? layout.rail + 1 : 0
        return form.margin(contentWidth: frame.width - rail)
    }

    private var look: Look {
        let style = appearance.style
        return Look(style: style, size: (style.size + (focused ? 4 : 0)) * percent / 100, dark: style.sheet.scheme(system) == .dark,
                    palette: appearance.palette, fonts: FontShelf.shared.version, bold: weight == .bold)
    }

    private var paper: Color { appearance.style.sheet.color ?? Color.tone(.paper) }

    var body: some View {
        ReaderLayer { destinations }
            .sheet(item: $editor) { editor in
                EditorView(editor: editor) { key in
                    // A copy opens on top of the article it came from.
                    if key != page.item.key { cited = page.sibling(key) }
                }
            }
            // A search found something beside the text.
            .onChange(of: page.aside, initial: true) {
                if page.aside != nil { pdf = false }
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
                if pdf { pdf = false }
                if let block = page.placeID, !page.shows(block, in: language) { showsBoth = true }
            }
            // Only somebody who asked for a place in the text leaves what was said. A new text does not.
            .onChange(of: page.jumps) { saying = false; transcript = false }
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
                Text("文字会再发给\(page.episodes?.assistant.choice?.model ?? "模型")，可能再产生一次费用。写好后换掉上一次写的内容，你自己改过的那一份会留在下面。")
            }
            .modifier(ListenQuestion(shown: $listening, offer: page.episodes?.offers[page.item.id]) { language in
                page.episodes?.start(page.item.id, title: page.document?.title ?? page.item.title, listens: language)
            })
            .confirmationDialog("移到废纸篓？", isPresented: $archiving, titleVisibility: .visible) {
                Button(label("移到废纸篓", "Move to Trash"), role: .destructive, action: archive)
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
                guard !Task.isCancelled else { return }
                checkedAccess = true
                if page.document != nil { await page.clipper?.look(page.item.id) }
            }
            .onChange(of: checkedAccess && page.document != nil, initial: true) {
                guard $1, openPDF, !requestedPDF, page.item.kind == .doc else { return }
                requestedPDF = true
                pdf = true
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
            .onAppear {
                active = true
                ownerTab = place.tab
                chrome.readerOwners[place.tab] = readerID
                if focused {
                    chrome.focusedReaders.insert(readerID)
                    chrome.readerPanelOpen = false
                }
                page.show(true)
            }
            .onDisappear {
                active = false
                if let ownerTab, chrome.readerOwners[ownerTab] == readerID {
                    chrome.readerOwners[ownerTab] = nil
                }
                chrome.focusedReaders.remove(readerID)
                ownerTab = nil
                position.resting?.cancel()
                page.show(false)
                Task { await page.leave() }
            }
            .onChange(of: chrome.readerRequest?.id) {
                guard let request = chrome.readerRequest, request.reader == readerID,
                      active, ownerTab == place.tab, form == .duo, !styling,
                      page.document != nil, !page.isOver, !startsOnPDF else { return }
                switch request.tool {
                case .notes:
                    if panel && tab == .notes { chrome.readerPanelOpen = false }
                    else { showNotes() }
                }
            }
            .onChange(of: page.document?.rev) {
                position.draftPlaces.removeAll()
                position.resting?.cancel()
                marking.undo = nil
                marking.footnote = nil
                marking.note = nil
                citation = nil
                transcript = false
                if page.document == nil {
                    marking = Marking()
                    kin = []
                    query = ""
                    tab = nil
                    saying = false
                    listing = false
                    citing = false
                    asking = false
                    visiting = nil
                    proving = false
                    tagging = false
                    subscriptions = false
                }
            }
    }

    private var destinations: some View {
        sheets
            .sheet(isPresented: $subscriptions) { StatusSheet(page: .feeds) }
            .sheet(item: $citation) { spot in
                if let episodes = page.episodes, page.document != nil {
                    ReadingCitation(page: page, episodes: episodes, revision: spot.revision,
                                    paragraph: spot.paragraph, section: spot.section, block: spot.block)
                }
            }
            .sheet(isPresented: $transcript) {
                if let episodes = page.episodes, page.document != nil, !page.isOver {
                    ReadingTranscript(page: page, episodes: episodes, start: saying ? part : nil,
                                      passage: transcriptPassage, revision: page.document?.rev)
                        .environment(\.look, look).id(page.document?.rev)
                }
            }
            .sheet(isPresented: $listing) { FilesView(page: page) }
            .fullScreenCover(item: $visiting) {
                // It stands outside of what hands these on to the text.
                OriginalView(item: page.item, address: $0, stored: page).environment(\.look, look).environment(\.colorScheme, appearance.style.sheet.scheme(system))
            }
            .sheet(isPresented: $asking) {
                if let episodes = page.episodes {
                    NavigationStack {
                        DiscussionView(discussion: episodes.discussion(.article(page.item.id)))
                            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(label("关闭", "Close")) { asking = false } } }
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
            .navigationDestination(isPresented: $pdf) {
                ReadingPDFEntry(page: page)
                    .pageBar()
                    .modifier(Followed(page: page))
                    .onAppear {
                        if form == .duo { chrome.readerPanelOpen = false }
                        place.readers += 1
                        page.show(true)
                    }
                    .onDisappear {
                        if form == .duo { chrome.readerPanelOpen = false }
                        place.readers -= 1
                        page.show(false)
                        Task { await page.leave() }
                    }
            }
            .navigationDestination(item: $cited) { ReaderView(page: $0) }
    }

    private var dressed: some View {
        ReaderLayer { textAndNotes }
            .environment(\.look, look)
            .environment(\.colorScheme, appearance.style.sheet.scheme(system))
            .environment(marking)
            .background(paper)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(paper, for: .navigationBar)
            .toolbarColorScheme(appearance.style.sheet == .theme ? nil : appearance.style.sheet.scheme(system), for: .navigationBar)
            .modifier(InlineHeader(tab: nil))
            .navigationBarBackButtonHidden(!columnRoot)
            .background { paper.ignoresSafeArea() }
            .paperBehindTabs(paper)
            .onAppear { place.readers += 1 }
            .onDisappear { place.readers -= 1 }
            .sheet(item: $marking.note) { NoteEditor(page: page, id: $0.id, made: $0.made, marking: marking) }
            .sheet(isPresented: $styling) {
                NavigationStack {
                    StyleView().toolbar { ToolbarItem(placement: .confirmationAction) { Button(label("完成", "Done")) { styling = false } } }
                }
                .environment(\.sparkMargin, margin)
                .presentationDetents([.medium, .large]).presentationBackgroundInteraction(.enabled(upThrough: .medium))
            }
    }

    /// Its name in the lists that are on the screen.
    private var name: ShelfItem.Key { session.current?.name(of: page) ?? page.item.key }

    /// This phone and the service have different texts of it.
    private var versions: [Connection.Version] { session.current?.isLocal == true ? session.local?.versions(of: name) ?? [] : [] }

    private func turn(to other: ShelfItem.Key) {
        guard other != name else { return }
        if focused {
            guard versions.contains(where: { $0.key == other }), let next = session.local?.page(other) else { return }
            follow()
            replace(next)
        } else if !place.swap(name, for: other) { cited = session.local?.page(other) }
    }

    /// The lists that the article was opened from.
    private var lists: Connection? { page.connection.map { $0.joint ?? $0 } }

    private var hasSaid: Bool { page.episodes?.offers[page.item.id]?.hasWords == true }

    private var episode: Bool { page.item.kind == .job || page.state.category == "播客" }

    private var separatesEpisodeDrafts: Bool {
        episode && page.summary != nil && !page.shown(asSummary: false, in: .both).isEmpty
    }


    private var bodyTitle: String {
        if episode || hasSaid && page.summary != nil { return label("整理稿", "Edited") }
        return isPaper ? label("原文", "Text") : label("正文", "Text")
    }

    private var summaryTitle: String { isPaper ? label("导读", "Guide") : label("小结", "Summary") }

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

    private func reveal(_ selected: ReadingPanelTab) {
        tab = selected
        chrome.readerPanelOpen = true
    }

    private func follow() {
        if !layout.inline { chrome.readerPanelOpen = false }
    }

    private func showNotes() { saying = false; reveal(.notes) }

    private func toggleContents() {
        if panel && (tab == .chapters || tab == nil && ReadingPeers(page) == nil) { chrome.readerPanelOpen = false } else { reveal(.chapters) }
    }

    private var context: some View {
        ReadingPaneContext(page: page, peers: ReadingPeers(page), headings: page.chapters(in: language),
                           whereabouts: whereabouts, hasRelated: !kin.isEmpty, selection: $tab, query: $query, go: go,
                           open: { item in
            guard let connection = page.connection, page.document != nil, !page.isOver else { return }
            follow()
            guard item.key != page.item.key, !connection.isGone(item) else { return }
            if sequence != nil { cited = connection.page(item) }
            else { replace(connection.page(item)) }
        }, follow: follow)
    }

    private var textAndNotes: some View {
        let inline = panel && layout.inline
        let hinge = layout.hinge
        return HStack(spacing: 0) {
            VStack(spacing: 0) {
                readerHeader
                content.frame(maxWidth: .infinity, maxHeight: .infinity)
                if page.document != nil && !startsOnPDF {
                    // Allocate a real row, so controls can never overlap a paragraph.
                    if delayedOffer, !saying, let episodes = page.episodes {
                        EpisodeBar(page: page, episodes: episodes)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, margin)
                    }
                    if focused { focusBar }
                }
            }
            .environment(\.sparkMargin, margin)
            .background {
                if !columnRoot {
                    ColumnReturn.Anchor(owner: returnToColumn).allowsHitTesting(false)
                }
            }
            .frame(minWidth: hinge?.start, maxWidth: hinge?.start ?? .infinity)
            // On the Duo the text runs on under the home indicator, to the edge of the screen.
            .clipShape(ClipOpenBelow(room: form == .duo ? 120 : 0))
            if inline {
                Color.tone(.rule).frame(width: 1)
                if let hinge { Color.clear.frame(width: max(0, hinge.end - hinge.start - 1)) }
                context.frame(width: hinge == nil ? layout.rail : nil)
            } else if hinge != nil { Spacer(minLength: 0) }
        }
        .modifier(ReadingDrawer(open: drawer, close: { chrome.readerPanelOpen = false }) {
            context.modifier(UndoBar(page: page, marking: marking))
        })
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
        .modifier(ColumnEdgeReturn(enabled: (!columnRoot || form == .duo) && active && !drawer && !styling, action: goBack))
    }

    private func openTranscript(at passage: ReaderPage.Stand? = nil) {
        transcriptPassage = passage ?? page.placeID.map { .init(page.section, $0) }
        transcript = true
    }

    private func cite(at passage: ArticleBlock? = nil) {
        guard !page.isOver, let revision = page.document?.rev, page.episodes != nil else { return }
        if let passage {
            citation = Citation(revision: revision, section: page.text, paragraph: passage.paragraph, block: passage.id)
        } else if let paragraph = page.paragraph, let block = page.placeID ?? page.current.first?.id {
            citation = Citation(revision: revision, section: page.section, paragraph: paragraph, block: block)
        }
    }

    /// Both drafts can share a section. Restore the last visible block of each, including its real section.
    private func choose(summary: Bool) {
        saying = false
        if separatesEpisodeDrafts {
            guard episodeSummary != summary else { return }
            episodeSummary = summary
        }
        if summary { unfolded = true }
        let target = section(summary)
        let saved = position.draftPlaces[summary]
        let visible = page.shown(asSummary: summary, in: language)
        let restored = saved.map { page.bilingual(in: target)?.visible($0.block, in: language) ?? $0.block }
        if let restored, visible.contains(where: { $0.id == restored }) {
            page.go(to: target, block: restored)
        } else if separatesEpisodeDrafts {
            position.target = Mark.head
            page.stands(at: nil)
            turns += 1
        } else if let first = visible.first {
            page.go(to: target, block: first.id)
        } else {
            go(summary ? .summary : .text)
        }
    }

    private func goBack() {
        if drawer || (form == .duo && panel) { chrome.readerPanelOpen = false }
        else if returnsToArticle { setFocus(false) }
        else if columnRoot { dismiss() }
        else { returnToColumn(dismiss) }
    }

    private var readerHeader: some View {
        HStack(spacing: 4) {
            if !columnRoot || returnsToArticle || form == .duo {
                Button(action: goBack) {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.backward").font(.system(size: 16, weight: .medium))
                        Text(backLabel).font(.subheadline).lineLimit(1).minimumScaleFactor(0.82)
                    }
                    .frame(minWidth: 44, minHeight: 44, alignment: .leading).contentShape(.rect)
                }
                .accessibilityIdentifier("reader.back")
                .accessibilityLabel(label("返回", "Back") + backLabel)
            }
            Spacer(minLength: 0)
            if page.document != nil && !startsOnPDF {
                if focused {
                    ReadingStar(page: page)
                    laterButton
                    moreButton
                } else {
                    // On the Duo the capsule is drawn lower than what can be touched, and its words are a size smaller.
                    let small = form == .duo
                    HStack(spacing: 0) {
                        Button(action: toggleContents) {
                            HStack(spacing: 4) {
                                Image(systemName: "list.bullet")
                                if form != .phone || !label.english { Text(label("目录", "Contents")).font(small ? .footnote : .subheadline) }
                            }.font(small ? .footnote : .body).padding(.horizontal, 8).frame(minWidth: 44, minHeight: 44).contentShape(.rect)
                        }.accessibilityLabel(label("目录", "Contents"))
                        Button { styling = true } label: {
                            Text(verbatim: "Aa").font(.system(size: small ? 15 : 18, weight: .medium))
                                .frame(width: 44, height: 44).contentShape(.rect)
                        }.accessibilityLabel(label("阅读与外观", "Reading settings"))
                        moreButton
                    }
                    .padding(.horizontal, 4)
                    .background(Color.tone(.ink).opacity(0.045), in: Capsule().inset(by: small ? 5 : 0))
                    .overlay(Capsule().inset(by: small ? 5 : 0).strokeBorder(Color.tone(.rule), lineWidth: 0.65))
                }
            } else {
                if versions.count > 1 { versionPicker }
                if sequence != nil {
                    Menu(label("切换文章", "Change article"), systemImage: "ellipsis") { sequenceActions }
                        .labelStyle(.iconOnly).frame(width: 44, height: 44)
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(styling)
        .padding(.horizontal, margin)
        .frame(maxWidth: .infinity, minHeight: form == .duo ? 58 : 56)
        .overlay(alignment: .bottom) { Color.tone(.rule).frame(height: 1) }
    }

    private var moreButton: some View {
        readerMenu.labelStyle(.iconOnly).menuIndicator(.hidden)
            .frame(width: 44, height: 44).contentShape(.rect)
            .accessibilityIdentifier("reader.more")
    }

    private var laterButton: some View {
        let later = page.state.later == true
        return Button { page.set(.later, !later) } label: {
            Image(systemName: later ? "bookmark.fill" : "bookmark").font(.system(size: 18))
                .foregroundStyle(Color.tone(later ? .accent : .muted))
                .frame(width: 44, height: 44).contentShape(.rect)
        }
        .accessibilityLabel(later ? label("从稍后再读移除", "Remove from Read Later") : label("稍后再读", "Read later"))
    }

    private var focusBar: some View {
        HStack(spacing: 0) {
            Button(action: toggleContents) { focusLabel(label("目录", "Contents"), icon: "list.bullet") }
            Menu { drafts } label: { focusLabel(label("文稿", "Text"), icon: "doc.text") }
                .menuIndicator(.hidden)
            Button { styling = true } label: { focusLabel(label("排版", "Layout"), icon: nil) }
            Button(action: showNotes) { focusLabel(label("笔记", "Notes"), icon: "square.and.pencil") }
        }
        .padding(.horizontal, 5)
        .frame(height: 62)
        .buttonStyle(.plain)
        .background(Color.tone(.side), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.tone(.rule), lineWidth: 0.8))
        .frame(maxWidth: 562)
        .padding(.horizontal, 21)
        .frame(height: 68)
        .disabled(styling)
        .accessibilityIdentifier("reader.focus.tools")
    }

    private func focusLabel(_ title: String, icon: String?) -> some View {
        VStack(spacing: 3) {
            if let icon { Image(systemName: icon).font(.system(size: 19)).frame(height: 23) }
            else { Text(verbatim: "Aa").font(.system(size: 18, weight: .medium)).frame(height: 23) }
            Text(title).font(.system(size: 11, weight: .medium)).lineLimit(1)
        }
        .frame(maxWidth: .infinity, minHeight: 48).contentShape(.rect)
    }

    @ViewBuilder private var drafts: some View {
        if page.summary != nil {
            Button(summaryTitle) { choose(summary: true) }
        }
        Button(bodyTitle) { choose(summary: false) }
        if hasSaid { Button(label("查看原话", "Transcript")) { openTranscript() } }
        if !saying, page.bilingual(in: page.text) != nil { languages.pickerStyle(.inline) }
        if versions.count > 1 {
            Menu(label("版本", "Versions")) {
                ForEach(versions, id: \.key) { version in
                    Button(version.title) { turn(to: version.key) }
                }
            }
        }
        if isPaper { Button(label("查看 PDF 原页", "View PDF")) { pdf = true } }
    }

    @ViewBuilder private var sequenceActions: some View {
        if let sequence {
            Button(label("上一篇", "Previous"), systemImage: "chevron.backward") { sequence.move(-1) }
                .disabled(sequence.index == 0)
            Button(label("下一篇", "Next"), systemImage: "chevron.forward") { sequence.move(1) }
                .disabled(sequence.index + 1 >= sequence.count)
        }
    }

    private var isPaper: Bool {
        guard page.item.kind == .doc else { return false }
        return page.paper != nil || page.state.category == "论文" || page.episodes?.offers[page.item.id]?.isPaper == true ||
            page.files.keys.contains { $0.lowercased().hasSuffix(".pdf") }
    }

    private var pdfEntry: some View {
        let names = page.files.keys.filter { $0.lowercased().hasSuffix(".pdf") }.sorted()
        let attachment = page.paper.flatMap { names.contains($0) ? $0 : nil } ?? (names.count == 1 ? names.first : nil)
        return HStack(spacing: 7) {
            Text("PDF").fontWeight(.semibold).foregroundStyle(Color.tone(.accent))
            if page.pictures == .ready && names.isEmpty {
                Text(label("未关联本地 PDF", "No PDF attached"))
            } else {
                if let pdfPages { Text(label("\(pdfPages)页", "\(pdfPages) pages")) }
                if let attachment {
                    let number = page.page(of: attachment) + 1
                    if number > 1 { Text(label("读到第\(number)页", "Page \(number)")) }
                }
                Spacer(minLength: 4)
                Button { pdf = true } label: {
                    Label(label("查看原页", "View PDF"), systemImage: "chevron.right")
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(RoomyButton())
                .foregroundStyle(Color.tone(.accent))
            }
        }
        .font(.subheadline).foregroundStyle(Color.tone(.muted))
        .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
        .overlay(alignment: .top) { Color.tone(.rule).frame(height: 1) }
        .overlay(alignment: .bottom) { Color.tone(.rule).frame(height: 1) }
        .task(id: page.document?.rev) {
            if page.isLocal { await page.loadFiles() }
        }
        .task(id: attachment.flatMap { page.files[$0] }) {
            guard let attachment, let data = page.files[attachment],
                  let document = PDFDocument(data: data), !document.isLocked else { pdfPages = nil; return }
            pdfPages = document.pageCount
        }
    }

    @ViewBuilder private var content: some View {
        if page.document != nil && startsOnPDF {
            ProgressView(label("正在打开 PDF…", "Opening PDF…"))
        } else if page.document != nil {
            Group {
                if saying, let episodes = page.episodes {
                    WordsOfEpisode(id: page.item.id, episodes: episodes, original: page.original, start: part, paper: paper)
                        .id([page.document?.rev, part])
                } else { article }
            }
            .modifier(UndoBar(page: page, marking: marking))
            // Below the text, because reading goes on in the middle of it and a bar above would move the lines.
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let since = page.offlineSince { offline(since) }
            }
        } else if let problem = page.problem {
            // Another text may lie on this phone. The capsule above leads there.
            ScrollView { Note(text: problem, action: (label("重试", "Retry"), { Task { await page.open() } })).padding(margin) }
        } else {
            ProgressView(label("正在读取…", "Loading…")).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var versionPicker: some View {
        VersionCapsule {
            [versions.map { one in
                VersionCapsule.Entry(title: one.title, isChosen: one.key == name) { turn(to: one.key) }
            }]
        }.disabled(styling)
    }

    private var readerMenu: some View {
        let state = page.state
        return Menu(label("更多", "More"), systemImage: "ellipsis") {
            if !focused {
                Button(label("专注阅读", "Focus"), systemImage: "viewfinder") { setFocus(true) }
                Menu(label("切换文稿", "Text"), systemImage: "doc.text") { drafts }
                Button(label("笔记", "Notes"), systemImage: "square.and.pencil") { showNotes() }
                Toggle(label("星标", "Star"), isOn: Binding(get: { state.starred == true }, set: { page.set(.starred, $0) }))
                Toggle(label("稍后再读", "Read later"), isOn: Binding(get: { state.later == true }, set: { page.set(.later, $0) }))
            }
            sequenceActions
            if let peers = ReadingPeers(page) {
                Button(label.peers(peers)) { reveal(.peers) }
            }
            if !saying, canAsk { Button(label("引用到复盘", "Cite in review")) { cite() } }
            if form == .phone && !chrome.isModal && place.finding == nil && chrome.sheet == nil {
                Button(label("全库搜索", "Search library"), systemImage: "magnifyingglass") {
                    place.search(ShelfFilter(), isPhone: true)
                }
                Button(label("新建或收录", "Add"), systemImage: "plus") { chrome.sheet = .capture }
            }
            if page.canTag { Button(label("标签", "Tags")) { tagging = true } }
            if canAsk { Button(label("追问…", "Ask…")) { asking = true } }
            Toggle(label("已读", "Read"), isOn: Binding(get: { state.read == true }, set: { page.set(.read, $0) }))
            if page.item.kind == .doc { Button(label("附件", "Attachments")) { listing = true } }
            if let clipper = page.clipper, page.hasWebPictures { Button(label("存下网页里的图片", "Save web images")) { Task { await clipper.fetchPictures(page.item.id) } } }
            if page.canEdit {
                Button(label("编辑标题和正文", "Edit title and text")) { editor = page.editor() }
                Button(label("移到废纸篓", "Move to Trash"), role: .destructive) { archiving = true }
            }
            if let episodes = page.episodes { EpisodeActions(page: page, episodes: episodes, listen: { listening = true }, again: { rewriting = true }) }
            if let original = page.original {
                if page.item.kind == .doc, let address = OriginalView.Address(original) { Button(label("原网页", "Original page")) { visiting = address } } else {
                    Link(page.item.kind == .job || Clipper.isVideo(original) ? "在浏览器打开视频" : "在浏览器打开原网页", destination: original)
                }
                // The page itself and nothing of the text, which others may have shared with this person only.
                ShareLink("分享原网页", item: original)
            }
        }
        .disabled(styling)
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
                heading.modifier(reports(nil, as: separatesEpisodeDrafts && episodeSummary ? .summary : .head))
                    .modifier(measured(Mark.head)).id(Mark.head)
                if separatesEpisodeDrafts && episodeSummary {
                    lines(asSummary: true)
                    Button { choose(summary: false) } label: {
                        Label(label("定位到整理稿", "Go to edited text"), systemImage: "arrow.right")
                            .labelStyle(.titleAndIcon).frame(minHeight: 44)
                    }
                    .buttonStyle(.plain).font(.subheadline.weight(.medium)).foregroundStyle(Color.tone(.accent))
                    .id(Mark.bar)
                } else if let summary, !separatesEpisodeDrafts {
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
                if !separatesEpisodeDrafts || !episodeSummary {
                    lines(asSummary: false)
                    Color.clear.frame(height: 1).id(Mark.last).onAppear { ending = true }.onDisappear { ending = false }.accessibilityHidden(true)
                        .onGeometryChange(for: Bool.self) { $0.frame(in: .scrollView).minY < ($0.bounds(of: .scrollView)?.height ?? 0) / 2 } action: { whereabouts.isAtEnd = $0 }
                    ReadingEnd(page: page, openNotes: { showNotes() }, openTags: { tagging = true }, ask: canAsk ? { asking = true } : nil).modifier(reports(nil, as: .end, mark: Mark.end)).modifier(measured(Mark.end)).id(Mark.end)
                    if !kin.isEmpty { RelatedRows(kin: kin) { cited = lists?.page($0) }.modifier(reports(nil, as: .end, mark: Mark.related)).modifier(measured(Mark.related)).id(Mark.related) }
                }
                if let sequence {
                    HStack {
                        sequenceActions
                    }
                    .buttonStyle(.plain).font(.subheadline).foregroundStyle(Color.tone(.accent))
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .accessibilityValue("\(sequence.index + 1) / \(sequence.count)")
                }
                PageEnd { position.end = $0 }.frame(height: 44).accessibilityHidden(true)
            }
            .scrollTargetLayout()
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { column = $0 }
            .padding(.horizontal, margin)
            .frame(maxWidth: .infinity)
        }
        .scrollPosition(id: followed, anchor: anchor)
        .opacity(placed && (page.episodes == nil || offersReady) ? 1 : 0)
        .task(id: page.document?.rev) {
            guard let episodes = page.episodes, let rev = page.document?.rev, offersRevision != rev else { return }
            await episodes.look(page.item.id)
            if !Task.isCancelled { offersRevision = rev }
            if !Task.isCancelled { offersReady = true }
        }
        .task {
            // A slow local metadata lookup must never block reading.
            try? await Task.sleep(for: .milliseconds(180))
            if !Task.isCancelled, !offersReady {
                // Keep late controls outside the title once the first paragraph is visible.
                delayedOffer = page.episodes != nil && page.episodes?.offers[page.item.id] == nil
                offersReady = true
            }
        }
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
        .onChange(of: placed && ending && !pdf && active && position.landing == landing) { if $1 { if !position.skipped { page.reachedEnd() } } else if placed, !whereabouts.isAtEnd { position.skipped = false } }
        .task(id: page.document?.rev) {
            await page.loadPictures()
            if page.hasWebPictures { await page.clipper?.completePictures(page.item.id) }
        }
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
        if separatesEpisodeDrafts {
            switch goal {
            case .summary: choose(summary: true); return
            case .text: choose(summary: false); return
            case .end, .related: episodeSummary = false
            }
        }
        if case .summary = goal { unfolded = true }
        position.target = switch goal { case .summary: Mark.bar; case .text: page.summary == nil ? Mark.head : Mark.line; case .end: Mark.end; case .related: Mark.related }
        turns += 1
    }

    /// Goes back to where the page rested, after everything on it has moved.
    private func stay() {
        guard position.rested, position.landing == landing else { return }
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
            Button(label("重试", "Retry")) { Task { await page.open() } }.buttonStyle(RoomyButton()).fontWeight(.medium).disabled(page.loading)
        }
        .font(.callout).foregroundStyle(Color.tone(.warm))
        .padding(.horizontal, margin).padding(.vertical, 6)
        .background(Color.tone(.soft))
    }

    private var languageChoice: Binding<Bilingual.Language> { Binding(get: { language }, set: { (chosen, showsBoth) = ($0, false) }) }

    private var languages: some View {
        Picker(label("语言", "Language"), selection: languageChoice) { ForEach(Bilingual.Language.allCases, id: \.self) { Text(label.language($0)).tag($0) } }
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
        var draftPlaces = [Bool: ReaderPage.Stand]()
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
        return FirstVisible(cover: isSummary && !separatesEpisodeDrafts && folds == true ? SummaryBar.height : 0, line: look.size * 1.5, block: stand?.block ?? 0, parts: parts) { block in
            guard active, !pdf, placed, position.landing == landing, self.landing == landing else { return }
            let new = stand.map { ReaderPage.Stand($0.section, block) }
            if case .text = part { whereabouts.move(to: .text(block)) } else { whereabouts.move(to: part) }
            position.below = mark
            // The page comes back to it, but keeps the place in the text.
            if case .end = part { return }
            if let new { position.draftPlaces[isSummary] = new }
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
        let startsInSummary = separatesEpisodeDrafts ? episodeSummary : target == Mark.bar && unfolded
        var aimed = target, part = startsInSummary ? Whereabouts.Part.summary : isEnd ? .end : .head, isCovered = false
        if let stand {
            let isSummary = page.isSummary(stand.block, in: stand.section)
            if separatesEpisodeDrafts { episodeSummary = isSummary }
            // What is asked for may be left out here, such as the name of a part.
            let block = page.bilingual(in: stand.section)?.visible(stand.block, in: language) ?? stand.block, shown = page.shown(asSummary: isSummary, in: language)
            if let found = shown.first(where: { $0.id >= block }) ?? shown.last {
                aimed = key(found.id, in: stand.section)
                part = isSummary ? .summary : .text(found.id)
                start = .init(stand.section, found.id)
                position.draftPlaces[isSummary] = start
                if isSummary, !separatesEpisodeDrafts, folds == true || column == 0 { (unfolded, isCovered) = (true, true) }
            }
        }
        defer { if !Task.isCancelled { whereabouts.move(to: part) } }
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
            let facts = page.line
            if !facts.isEmpty {
                Text(simplified: facts.joined(separator: " · ")).font(.footnote).foregroundStyle(Color.tone(.muted)).tightDigits().padding(.bottom, 10)
            }
            ArticleTitle(text: page.document?.title ?? page.item.title)
            if isPaper { pdfEntry.padding(.top, 10) }
            if episode, page.isLocal, let feeds = session.subscriptions {
                SoloJoinBar(page: page, feeds: feeds) { subscriptions = true }
            }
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
            if !delayedOffer, let episodes = page.episodes, page.document != nil { EpisodeBar(page: page, episodes: episodes) }
        }
        .foregroundStyle(Color.tone(.ink)).frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 22).padding(.bottom, 12)
        .overlay(alignment: .bottom) { Color.tone(.rule).frame(height: 1) }
        .padding(.bottom, page.summary == nil ? textGap : 4)
    }
}

/// The passages a report quotes, by the numbers in its text.
private struct OriginView: View {
    @ScaledMetric(relativeTo: .body) private var quoteSize: CGFloat = 17
    let page: ReaderPage
    let open: (ReaderPage) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(Array((page.origin?.sources ?? []).enumerated()), id: \.offset) { index, source in
                    Button { if source.state != .unavailable, let page = page.page(of: source) { open(page) } } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text("\(index + 1)").monospacedDigit().foregroundStyle(Color.tone(.muted))
                            VStack(alignment: .leading, spacing: 5) {
                                if source.state != .unavailable, let title = source.title { Text(verbatim: title).font(.rowTitle).foregroundStyle(Color.tone(.ink)) }
                                if source.state == .current || source.state == .moved, let quote = source.quote { Text(verbatim: ArticleText.plain(quote)).font(.passage(quoteSize)).lineLimit(4).foregroundStyle(Color.tone(.muted)) }
                                if let state = words(source.state) { Text(state).font(.meta).foregroundStyle(Color.tone(.warm)) }
                            }
                        }
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
                    }
                    .buttonStyle(.plain).disabled(source.id == nil || source.state == .unavailable)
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

/// Like `clipped()`, which would also cut what a list draws below the safe area.
private nonisolated struct ClipOpenBelow: Shape {
    let room: CGFloat

    func path(in rect: CGRect) -> Path { Path(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height + room)) }
}
