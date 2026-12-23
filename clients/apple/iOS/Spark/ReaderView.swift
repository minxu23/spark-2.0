import SparkCore
import SparkMobile
import SwiftUI

struct ReaderView: View {
    let page: ReaderPage
    @State private var top: Int?
    @State private var marking = Marking()
    @State private var panel = false
    @State private var styling = false
    @State private var listing = false
    @State private var wide = false
    @Environment(\.scenePhase) private var phase
    @Environment(\.colorScheme) private var system
    /// Percent, because the metric rounds to parts of a point.
    @ScaledMetric(relativeTo: .body) private var percent = 100.0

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
            // Beside the text only where that leaves enough room to read.
            .onGeometryChange(for: Bool.self) { $0.size.width >= 900 } action: { wide = $0 }
            .inspector(isPresented: Binding(get: { panel && wide }, set: { if wide { panel = $0 } })) {
                NotesPanel(page: page) {}.environment(marking).inspectorColumnWidth(min: 300, ideal: 340, max: 390)
            }
            .sheet(isPresented: Binding(get: { panel && !wide }, set: { if !wide { panel = $0 } })) {
                NavigationStack {
                    NotesPanel(page: page) { panel = false }.environment(marking)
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
                    Image(.star).padding(4)
                        .background(Color.tone(state.starred == true ? .mark : .paper).opacity(state.starred == true ? 1 : 0), in: Circle())
                }
                .accessibilityLabel("星标").accessibilityAddTraits(state.starred == true ? .isSelected : [])
                Button("阅读与外观", systemImage: "textformat.size") { styling = true }
                Button("笔记", image: .notes) { panel.toggle() }
                Menu("更多", systemImage: "ellipsis.circle") {
                    if outline.count > 1 {
                        Menu("目录") {
                            ForEach(outline, id: \.id) { heading in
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
                }
                Color.clear.frame(height: 1).id(-2).onAppear { page.reachedEnd() }.accessibilityHidden(true)
            }
            .scrollTargetLayout()
            .frame(maxWidth: appearance.style.width)
            .padding(.horizontal, appearance.style.margin).padding(.bottom, 60)
            .frame(maxWidth: .infinity)
        }
        .scrollPosition(id: $top, anchor: .top)
        // Each draft is its own scroll view, so changing to the other one keeps both places.
        .id(page.section)
        .onAppear { top = page.placeID }
        // A newer text arrived while the older one was open, and a quote points into it.
        .onChange(of: page.document?.rev) { if let place = page.placeID { top = place } }
        .onChange(of: page.jumps) { top = page.placeID }
        .onChange(of: top) { if top != -2 { page.placeID = top } }
        .task(id: page.document?.rev) { await page.loadPictures() }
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
                Picker("稿件", selection: Binding(get: { page.section }, set: page.show)) {
                    ForEach(page.sections, id: \.self) { Text($0.title(page.item.kind)).tag($0) }
                }
                .pickerStyle(.segmented).fixedSize()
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

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(text.map(ArticleText.inline) ?? "没有找到这条脚注。").textSelection(.enabled)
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
