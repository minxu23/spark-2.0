import AppKit
import SparkCore
import SparkMobile
import SwiftUI

/// One stored paragraph as the reader shows it, with the marks on its words.
struct MarkedParagraph: View {
    let blocks: [ArticleBlock]
    let section: ReadingSection
    let model: ExactMarksModel
    let marks: Bool
    let open: (String) -> Void
    let act: (_ writes: Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(blocks) { MarkedBlock(block: $0, path: [], page: self) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct MarkedBlock: View {
    let block: ArticleBlock
    let path: [Int]
    let page: MarkedParagraph
    var quoted = false

    private var place: [Int] { path + [block.id] }

    var body: some View {
        switch block.kind {
        case .heading(let level, let text): words(text, place, .heading(level))
        case .paragraph(let text): words(text, place)
        case .item(let text, let marker, let depth):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: marker).foregroundStyle(Theme.muted).monospacedDigit().accessibilityHidden(marker == "•")
                words(text, place)
            }
            .padding(.leading, Double(depth) * 18)
        case .quote(let blocks):
            VStack(alignment: .leading, spacing: 8) {
                ForEach(blocks) { AnyView(MarkedBlock(block: $0, path: place, page: page, quoted: true)) }
            }
            .padding(.leading, 12)
            .overlay(alignment: .leading) { Rectangle().fill(Theme.rule).frame(width: 2) }
        case .code(let text), .formula(let text):
            Text(verbatim: text).font(.system(size: 13, design: .monospaced)).textSelection(.enabled).padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.sidebar, in: .rect(cornerRadius: 6))
        case .table(let header, let rows):
            Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 8) {
                GridRow {
                    ForEach(Array(header.enumerated()), id: \.offset) { _, cell in
                        Text(verbatim: ArticleText.plain(cell)).fontWeight(.semibold).foregroundStyle(Theme.muted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                ForEach(Array(rows.enumerated()), id: \.offset) { row, cells in
                    Divider()
                    GridRow {
                        ForEach(Array(cells.enumerated()), id: \.offset) { column, cell in words(cell, place + [row, column], .small) }
                    }
                }
            }
            .padding(10).background(Theme.sidebar, in: .rect(cornerRadius: 6))
        case .image(let alt, let source):
            Text(verbatim: "［图片：\(alt.isEmpty ? ArticleBlock.attachment(source) ?? "外部图片" : alt)］").foregroundStyle(Theme.muted)
        case .rule: Divider()
        case .footnote(let label, let text):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: label).font(.caption).foregroundStyle(Theme.accent)
                words(text, place, .small)
            }
        }
    }

    private func words(_ text: String, _ path: [Int], _ role: MarkedDrawing.Role = .body) -> some View {
        MarkedWords(source: text, path: path, role: role, quoted: quoted, page: page)
    }
}

/// Everything one text needs to be drawn. An equal one leaves the text view alone, so a selection survives.
struct MarkedDrawing: Equatable {
    enum Role: Equatable { case body, small, heading(Int) }
    struct Mark: Equatable { let id: String; let range: Range<Int>; let noted: Bool }

    let source: String
    let role: Role
    let quoted: Bool
    let face: String
    let size: Double
    let line: Double
    let palette: AppPalette
    let marks: [Mark]

    private static let scheme = "spark-mark"

    static func mark(_ link: Any) -> String? {
        guard let url = link as? URL, url.scheme == scheme else { return nil }
        return url.lastPathComponent
    }

    private var font: NSFont { NSFont(name: face, size: points) ?? .systemFont(ofSize: points) }
    /// From the top of the text to the line its first words stand on.
    @MainActor var baseline: Double { NSLayoutManager().defaultBaselineOffset(for: font) }

    private var points: Double {
        switch role {
        case .body: size
        case .small: size * 0.88
        case .heading(let level): size * (level <= 2 ? 1.25 : 1.1)
        }
    }

    @MainActor func draw() -> (text: NSAttributedString, map: TextMap) {
        let base = font, manager = NSFontManager.shared
        let isHeading = if case .heading = role { true } else { false }
        let heavy = manager.convert(base, toHaveTrait: .boldFontMask)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = isHeading ? points * 0.2 : max(0, points * (line - 1.28))
        let color = NSColor(quoted ? Theme.muted : Theme.ink), result = NSMutableAttributedString()
        var map = TextMap()
        let text = ArticleText.inline(source)
        for run in text.runs {
            let words = String(text[run.range].characters), intent = run.inlinePresentationIntent ?? []
            var style: [NSAttributedString.Key: Any] = [.font: base, .foregroundColor: color, .paragraphStyle: paragraph]
            if isHeading || intent.contains(.stronglyEmphasized) {
                style[.font] = heavy
                // Many Chinese fonts have one weight only. A heading is drawn thicker, words in the text change face.
                if heavy == base {
                    if isHeading { style[.strokeWidth] = -3 }
                    else {
                        style[.font] = NSFont.systemFont(ofSize: points, weight: .semibold)
                        style[.languageIdentifier] = "zh-Hans"
                        // 苹方 is taller than the face around it, and its lines would stand further apart.
                        let height = NSLayoutManager().defaultLineHeight(for: base)
                        paragraph.minimumLineHeight = height
                        paragraph.maximumLineHeight = height
                    }
                }
            }
            if intent.contains(.emphasized) { style[.obliqueness] = 0.16 }
            if intent.contains(.strikethrough) { style[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if intent.contains(.code) || run[FormulaAttribute.self] != nil {
                style[.font] = NSFont.monospacedSystemFont(ofSize: points * 0.88, weight: .regular)
            }
            if run[HighlightAttribute.self] == true { style[.backgroundColor] = NSColor(Theme.selection) }
            if let link = run.link {
                style[.link] = link
                style[.foregroundColor] = NSColor(Theme.accent)
            }
            if run[FootnoteAttribute.self] != nil {
                style[.font] = NSFont.systemFont(ofSize: points * 0.7)
                style[.baselineOffset] = points * 0.35
            }
            result.append(NSAttributedString(string: words, attributes: style))
            map.add(words)
        }
        for mark in marks {
            guard let range = map.view(mark.range) else { continue }
            result.addAttribute(.backgroundColor, value: NSColor(Theme.mark), range: range)
            if mark.noted {
                result.addAttributes([.underlineStyle: NSUnderlineStyle.thick.rawValue, .underlineColor: NSColor(Theme.gold)], range: range)
            }
            // A web address inside a mark still opens.
            result.enumerateAttribute(.link, in: range) { link, part, _ in
                if link == nil, let own = URL(string: "\(Self.scheme):///\(mark.id)") { result.addAttribute(.link, value: own, range: part) }
            }
        }
        return (result, map)
    }
}

private struct MarkedWords: View {
    let source: String
    let path: [Int]
    let role: MarkedDrawing.Role
    let quoted: Bool
    let page: MarkedParagraph
    @Environment(ReaderPreferences.self) private var preferences: ReaderPreferences?

    var body: some View {
        let style = preferences?.layout ?? .init(), model = page.model
        let marks = model.shown(page.section, path).map { MarkedDrawing.Mark(id: $0.id, range: $0.range, noted: $0.noted) }
        // The sheet is narrower than the reader.
        let drawing = MarkedDrawing(source: source, role: role, quoted: quoted, face: style.body, size: min(style.size, 17), line: style.line,
                                    palette: PaletteSelection.app.value, marks: marks)
        let selected = model.selection.map { $0.section == page.section && $0.path == path } ?? false
        let baseline: CGFloat = drawing.baseline
        SelectableWords(drawing: drawing, selected: selected, marks: page.marks, open: page.open, act: page.act) { range in
            if let range {
                model.selection = .init(section: page.section, path: path, range: range)
            } else if selected {
                model.selection = nil
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // The text view does not tell SwiftUI, and the sign of a list would stand a line too high.
        .alignmentGuide(.firstTextBaseline) { _ in baseline }
    }
}

/// The system text view, because SwiftUI does not tell which words are selected.
private struct SelectableWords: NSViewRepresentable {
    let drawing: MarkedDrawing
    /// Whether the selection of the page is in this text. Only one text has one.
    let selected: Bool
    let marks: Bool
    let open: (String) -> Void
    let act: (Bool) -> Void
    let select: (Range<Int>?) -> Void

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var words: SelectableWords
        var drawing: MarkedDrawing?
        var map = TextMap()
        var updating = false

        init(_ words: SelectableWords) { self.words = words }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !updating, let view = notification.object as? NSTextView else { return }
            words.select(map.text(view.selectedRange()))
        }

        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            if let id = MarkedDrawing.mark(link) {
                words.open(id)
                return true
            }
            if let url = link as? URL, let address = ArticleBlock.webAddress(url.absoluteString) { NSWorkspace.shared.open(address) }
            return true
        }

        func textView(_ view: NSTextView, menu: NSMenu, for event: NSEvent, at charIndex: Int) -> NSMenu? {
            guard words.marks, view.selectedRange().length > 0 else { return menu }
            for (index, item) in [("划线", #selector(mark)), ("写笔记", #selector(write))].enumerated() {
                let entry = NSMenuItem(title: item.0, action: item.1, keyEquivalent: "")
                entry.target = self
                menu.insertItem(entry, at: index)
            }
            menu.insertItem(.separator(), at: 2)
            return menu
        }

        @objc private func mark() { words.act(false) }
        @objc private func write() { words.act(true) }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextView {
        let storage = NSTextStorage(), layout = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        let view = NSTextView(frame: .zero, textContainer: container)
        view.isEditable = false
        view.isSelectable = true
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        view.linkTextAttributes = [.cursor: NSCursor.pointingHand]
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.delegate = context.coordinator
        return view
    }

    func updateNSView(_ view: NSTextView, context: Context) {
        let coordinator = context.coordinator
        coordinator.words = self
        coordinator.updating = true
        defer { coordinator.updating = false }
        if coordinator.drawing != drawing {
            let selection = view.selectedRange(), (text, map) = drawing.draw()
            coordinator.drawing = drawing
            coordinator.map = map
            view.textStorage?.setAttributedString(text)
            if selected, NSMaxRange(selection) <= text.length { view.setSelectedRange(selection) }
        }
        if !selected, view.selectedRange().length > 0 { view.setSelectedRange(NSRange(location: 0, length: 0)) }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0, width.isFinite, let container = nsView.textContainer, let layout = nsView.layoutManager else { return nil }
        if container.size.width != width { container.size = CGSize(width: width, height: .greatestFiniteMagnitude) }
        layout.ensureLayout(for: container)
        return CGSize(width: width, height: ceil(layout.usedRect(for: container).height))
    }
}

/// The marks of the open material, with the notes and what has to be checked.
struct ExactMarksList: View {
    @Bindable var model: ExactMarksModel
    let locked: Bool
    let go: (ExactMark) -> Void
    let change: (ExactMarksModel.Change) -> Void
    @State private var removing: String?
    @FocusState private var writing: Bool
    /// One change at a time. The one that is waiting for another try goes first.
    private var held: Bool { locked || model.pending != nil }

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if !model.notice.isEmpty { Text(model.notice).foregroundStyle(Theme.gold) }
                    if let pending = model.pending, !model.busy { Button("重试保存") { change(pending) }.disabled(locked) }
                    if !model.kept.isEmpty { kept }
                    if let orphan = model.orphan {
                        remark("这条划线在另一台设备上删掉了。保存笔记会恢复它。")
                        editor(orphan.id)
                    }
                    if model.marks.isEmpty {
                        Text("在正文里选中文字，就能划线或写笔记。手机和网页上的划线也在这里。").foregroundStyle(Theme.muted)
                    }
                    ForEach(model.ordered, id: \.id) { id, mark in
                        row(id, mark).id(id)
                        Divider()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: model.editing?.id, initial: true) { _, id in
                guard let id else { return }
                scroll.scrollTo(id)
                writing = true
            }
        }
        .confirmationDialog("删除这处划线和笔记？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { id in
            Button("删除", role: .destructive) { remove(id) }
        } message: { _ in Text("所有设备上都会消失，不能恢复。") }
    }

    private var kept: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("没有保存的笔记").font(.headline)
            ForEach(Array(model.kept.enumerated()), id: \.offset) { Text(verbatim: $1).textSelection(.enabled) }
            Button("清除") { model.forgetKept() }
        }
    }

    @ViewBuilder private func row(_ id: String, _ mark: ExactMark) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let quote = model.spots[id]?.words ?? mark.quote.map(ArticleText.plain) {
                Text(verbatim: quote).lineLimit(4).foregroundStyle(Theme.muted).padding(.leading, 8)
                    .overlay(alignment: .leading) { Rectangle().fill(Theme.mark).frame(width: 3) }
            }
            if mark.state == .changed { remark("待核对：原文已经改动，没有找到这一处。") }
            if mark.state == .moved { remark("原文改过，这一处的位置变了，请核对。") }
            if model.editing?.id == id {
                editor(id)
            } else {
                if !mark.note.isEmpty { Text(verbatim: mark.note).textSelection(.enabled) }
                HStack(spacing: 12) {
                    if mark.range != nil { Button("看原文") { go(mark) } }
                    if mark.state == .moved { Button("位置没错") { change(.confirm(id)) }.disabled(held) }
                    Button(mark.note.isEmpty ? "写笔记" : "编辑") { edit(id) }.disabled(held)
                    Button("删除") { if mark.note.isEmpty { remove(id) } else { removing = id } }.disabled(held)
                }
                .buttonStyle(.link).font(.callout)
            }
        }
    }

    private func remark(_ text: String) -> some View { Text(text).font(.caption).foregroundStyle(Theme.gold) }

    private func editor(_ id: String) -> some View {
        let count = model.editing?.words.unicodeScalars.count ?? 0
        return VStack(alignment: .leading, spacing: 6) {
            TextEditor(text: Binding(get: { model.editing?.text ?? "" }, set: { model.editing?.text = $0 }))
                .focused($writing).frame(minHeight: 72, maxHeight: 180).scrollContentBackground(.hidden)
                .padding(4).background(Theme.soft, in: .rect(cornerRadius: 6))
                .overlay { RoundedRectangle(cornerRadius: 6).stroke(Theme.field) }
                .accessibilityLabel("笔记")
            if count > ExactMarksModel.noteLimit { remark("笔记最多 \(ExactMarksModel.noteLimit) 字，现在 \(count) 字。") }
            HStack {
                Button("取消") { model.editing = nil }
                Button("保存笔记") { if let note = model.written() { change(note) } else { model.editing = nil } }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.return, modifiers: .command)
                    .disabled(held || count > ExactMarksModel.noteLimit)
            }
        }
    }

    /// Opening another note saves the one before it, so its words are not dropped.
    private func edit(_ id: String) {
        guard let note = model.written() else {
            if model.editing?.isChanged != true { model.edit(id) }
            return
        }
        change(note)
        model.edit(id)
    }

    private func remove(_ id: String) {
        guard !held, let removal = model.removal(id) else { return }
        if model.editing?.id == id { model.editing = nil }
        change(removal)
    }
}
