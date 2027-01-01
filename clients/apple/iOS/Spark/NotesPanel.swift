import SparkCore
import SparkMobile
import SwiftUI

/// The notes of one article: exact highlights, and the paragraph notes that Mac and Web write.
struct NotesPanel: View {
    let page: ReaderPage
    /// A narrow drawer closes when a note is followed.
    let follow: () -> Void
    @Environment(Marking.self) private var marking
    @ReadingLanguage private var label
    @State private var reflection = ""
    @State private var copied = false
    @State private var editing: Editing?
    @State private var discarding: EarlierNotes.Item?
    /// The note that was tapped last. Beside the text it offers to be written on.
    @State private var followed: UUID?

    private struct Editing: Identifiable {
        let mark: ReadingMark
        var id: String { mark.section.rawValue + "\(mark.paragraph)" }
    }

    @FocusState private var writing: Bool

    var body: some View {
        let own = page.marked, others = page.document?.marks ?? [], all = page.notesText
        List {
            Button {
                addNote()
            } label: {
                Label(label("划线并写笔记", "Highlight and annotate"), systemImage: "square.and.pencil")
                    .font(.subheadline.weight(.medium)).foregroundStyle(Color.tone(.accent))
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
            }
            .buttonStyle(.plain).plainRow()
            .accessibilityHint(label("给当前段落加整段划线并打开笔记", "Highlight the visible paragraph and open its note"))
            if let problem = page.notesProblem { Note(text: problem).plainRow() }
            if !all.isEmpty {
                HStack(spacing: 24) {
                    Button(copied ? label("已复制", "Copied") : label("复制全部笔记", "Copy all notes")) {
                        UIPasteboard.general.string = all
                        copied = true
                    }
                    ShareLink(label("分享", "Share"), item: all)
                }
                .buttonStyle(RoomyButton()).font(.callout).labelStyle(.titleOnly).plainRow()
                .onChange(of: all) { copied = false }
            }
            Section {
                TextField(label("读完有什么想法？", "Your thoughts…"), text: Binding(get: { reflection }, set: { reflection = $0; page.setReflection($0) }), axis: .vertical).lineLimit(2...12)
                    .foregroundStyle(Color.tone(.ink)).frame(minHeight: 44)
                    .focused($writing).modifier(Written(page: page, isWriting: writing))
                    .padding(10).background(Color.tone(.soft), in: .rect(cornerRadius: 10))
                    .plainRow()
                if page.canSync, reflection.unicodeScalars.count > ReaderPage.reflectionLimit {
                    Note(text: "超过 \(ReaderPage.reflectionLimit) 字的读后感只留在这台设备上。").plainRow()
                }
            } header: {
                SectionTitle(label("读后感", "Reflection"), detail: page.canSync ? label("在 Mac 和网页版显示为备注", "A remark on Mac and web") : page.record.isShared ? label("同步已关闭", "Sync off") : label("仅本机", "On this device"))
            }
            Section {
                if own.isEmpty { Note(text: label("在正文里选中文字，就能划线或写笔记。", "Select text in the article to highlight it or add a note.")).plainRow() }
                ForEach(own) { marked in
                    let highlight = marked.last, spot = page.spots[marked.id]
                    row(quote: marked.quote, note: highlight.note,
                        remark: marked.parts.lazy.compactMap { remark($0, page.spots[$0.id]) }.first) {
                        if let block = spot?.path.first { page.go(to: highlight.section, block: block); followed = highlight.id; follow() } else { marking.note = .init(id: highlight.id) }
                    }
                    .swipeActions {
                        Button(label("删除", "Delete"), role: .destructive) { marking.remove(marked.ids, from: page) }.tint(.red)
                        Button(label("编辑", "Edit")) { marking.note = .init(id: highlight.id) }.tint(Color.tone(.swipe))
                    }
                    .contextMenu {
                        if page.moved.contains(highlight.id) { Button(label("确认新位置", "Confirm position")) { page.confirmPlace(highlight.id) } }
                        Button(label("编辑批注", "Edit note")) { marking.note = .init(id: highlight.id) }
                        Button(label("删除", "Delete"), role: .destructive) { marking.remove(marked.ids, from: page) }
                    }
                    if followed == highlight.id {
                        Button(highlight.note.isEmpty ? "写批注" : "改批注") { marking.note = .init(id: highlight.id) }.buttonStyle(RoomyButton()).font(.callout).plainRow()
                    }
                    if page.moved.contains(highlight.id) {
                        Button("位置对，就放在这里") { page.confirmPlace(highlight.id) }.buttonStyle(RoomyButton()).font(.callout).plainRow()
                    }
                }
            } header: {
                SectionTitle(label("划线与笔记", "Highlights and notes"), detail: page.canSync ? page.record.waits ? label("等待同步", "Pending sync") : "" : page.record.isShared ? label("同步已关闭", "Sync off") : label("仅本机", "On this device"))
            }
            if !others.isEmpty {
                Section {
                    ForEach(Array(others.enumerated()), id: \.offset) { _, mark in
                        if page.canEditMarks {
                            row(quote: page.quote(of: mark), note: mark.note, remark: nil) { page.go(to: mark); follow() }
                                .swipeActions { Button(label("编辑", "Edit")) { editing = .init(mark: mark) }.tint(Color.tone(.swipe)) }
                                .contextMenu { Button("编辑或删除") { editing = .init(mark: mark) } }
                                .accessibilityAction(named: "编辑") { editing = .init(mark: mark) }
                        } else {
                            row(quote: page.quote(of: mark), note: mark.note, remark: nil) { page.go(to: mark); follow() }
                        }
                    }
                } header: {
                    SectionTitle(label("段落批注", "Paragraph notes"), detail: page.canEditMarks ? label("来自 Mac 和网页版", "Mac and web") : label("只读", "Read only"))
                }
            }
            if let earlier = page.earlier, !earlier.items.isEmpty {
                Section {
                    if let problem = page.markProblem { Note(text: problem).plainRow() }
                    ForEach(earlier.items) { note in former(note) }
                    if earlier.more { Note(text: "还有更多，处理完这些再显示。").plainRow() }
                } header: {
                    SectionTitle(label("改稿前的批注", "Previous annotations"), detail: label("请核对", "Check placement"))
                }
            }
        }
        .pageList()
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: page.record.reflection) { if $1 != reflection { reflection = $1 } }
        .onAppear { reflection = page.record.reflection }
        .sheet(item: $editing) { MarkEditor(page: page, mark: $0.mark) }
        .confirmationDialog("丢弃这条批注？", isPresented: Binding(get: { discarding != nil }, set: { if !$0 { discarding = nil } }),
                            titleVisibility: .visible, presenting: discarding) { note in
            Button(label("丢弃", "Discard"), role: .destructive) { Task { _ = await page.discard(note) } }
        } message: { note in
            Text(verbatim: note.note.isEmpty ? "所有设备上都不再显示，不能恢复。" : "「\(note.note.prefix(60))」会从所有设备上消失，不能恢复。")
        }
    }

    /// Use the same scalar range and block path as text selection. Never guess a nested leaf.
    private func addNote() {
        guard page.document != nil, !page.isOver, !page.isGlance else { return }
        let index = page.place ?? 0
        guard page.current.indices.contains(index) else { writing = true; return }
        let block = page.current[index]
        let source: String
        switch block.kind {
        case .paragraph(let text), .heading(_, let text), .item(let text, _, _): source = text
        default:
            marking.failure = label("请在正文中选中要写笔记的文字。", "Select the text to annotate in the article.")
            return
        }
        let range = 0..<ArticleText.plain(source).unicodeScalars.count
        let path = [block.id]
        if let known = page.highlights(at: path, in: page.section).first(where: { $0.range == range }) {
            marking.note = .init(id: page.marked(with: known.highlight.id)?.last.id ?? known.highlight.id)
            return
        }
        guard !range.isEmpty, let id = page.highlight(range, at: path, in: page.section) else {
            marking.failure = page.notesProblem ?? label("这里没有可以划线的文字。", "No text available to highlight.")
            return
        }
        marking.note = .init(id: id, made: [id])
    }

    /// A note whose paragraph was edited. Nothing moves by itself: the person puts it back or lets it go.
    private func former(_ note: EarlierNotes.Item) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let quote = note.quote {
                QuoteRecord(words: quote, note: note.note).textSelection(.enabled)
            } else if !note.note.isEmpty {
                CommentBox(text: note.note).textSelection(.enabled)
            }
            HStack(spacing: 24) {
                if note.places.count == 1, let place = note.places.first {
                    Button(label("放回原段", "Restore to passage")) { Task { _ = await page.putBack(note, at: place, in: note.section) } }.fontWeight(.medium)
                } else if note.places.count > 1 {
                    Menu("放回…") {
                        ForEach(note.places, id: \.self) { place in
                            Button("第\(place + 1)段") { Task { _ = await page.putBack(note, at: place, in: note.section) } }
                        }
                    }
                } else {
                    // Asked when it is tapped, because the panel does not follow the scrolling.
                    Button("放到正在读的这一段") {
                        guard let here = page.paragraph else { return }
                        Task { _ = await page.putBack(note, at: here, in: page.section) }
                    }
                }
                Button(label("丢弃", "Discard"), role: .destructive) { discarding = note }.foregroundStyle(Color.tone(.warm))
            }
            .buttonStyle(RoomyButton()).font(.callout).disabled(page.savingMark)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .plainRow()
    }

    private func remark(_ highlight: Highlight, _ spot: Spot?) -> String? {
        if spot == nil { return "待核对：原文已经改动，没有找到这一处。" }
        if page.moved.contains(highlight.id) { return "原文改过，这一处的位置变了，请核对。" }
        if highlight.doubled == true { return "两台设备都改过这条笔记，两份都留着，请核对。" }
        if page.canSync, page.stuck.contains(highlight.id) { return "这一处没能同步，只在这台设备上。" }
        return nil
    }

    private func row(quote: String?, note: String, remark: String?, open: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let quote {
                QuoteRecord(words: quote, note: note, open: open)
                if let remark { Text(remark).font(.meta).foregroundStyle(Color.tone(.warm)) }
            } else {
                // The words were not found again. The row still opens what was written.
                Button(action: open) {
                    VStack(alignment: .leading, spacing: 6) {
                        if !note.isEmpty { CommentBox(text: note) }
                        if let remark { Text(remark).font(.meta).foregroundStyle(Color.tone(.warm)) }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .plainRow()
    }
}

/// One note. Every change is kept at once, so closing the sheet loses nothing.
struct NoteEditor: View {
    @ReadingLanguage private var label
    @Environment(\.sparkMargin) private var margin
    let page: ReaderPage
    let id: UUID
    let made: [UUID]
    let marking: Marking
    /// Not where an earlier highlight is shown again, which stays as it is.
    var removable = true
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    /// What the page made of it. Letters that an input method still puts together may be more than fit.
    @State private var kept: String?
    /// What belongs together when the sheet opens. Without its note a highlight would also join the next one.
    @State private var marked: ReaderPage.Marked?
    @FocusState private var writing: Bool
    @Environment(\.dynamicTypeSize) private var size
    @ScaledMetric(relativeTo: .body) private var quoteSize: CGFloat = 17

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                // Very large letters need the room for the note.
                if !size.isAccessibilitySize, let quote = (marked ?? page.marked(endingWith: id))?.quote ?? highlight?.quote {
                    ScrollView { Text(verbatim: quote).font(.passage(quoteSize)).foregroundStyle(Color.tone(.muted)).quotedLettering().frame(maxWidth: .infinity, alignment: .leading) }
                        .frame(maxHeight: 110).fixedSize(horizontal: false, vertical: true)
                }
                if highlight?.doubled == true { Text("另一台设备也改过这条。这里是那台设备写的，你写的另存成了一条。").font(.meta).foregroundStyle(Color.tone(.warm)) }
                TextEditor(text: $text)
                    .focused($writing).modifier(Written(page: page, isWriting: writing)).modifier(Limited(text: $text, kept: kept ?? ""))
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .background(Color.tone(.soft), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .accessibilityLabel("笔记")
                HStack {
                    if let problem = page.notesProblem { Text(simplified: problem).foregroundStyle(Color.tone(.warm)) }
                    Spacer()
                    if text.unicodeScalars.count > Highlight.noteLimit - 200 { Text("\(text.unicodeScalars.count)/\(Highlight.noteLimit)").monospacedDigit() }
                }
                .font(.meta).foregroundStyle(Color.tone(.muted))
            }
            .foregroundStyle(Color.tone(.ink))
            .padding(margin)
            .background(Color.tone(.paper))
            .smallTitle(label("笔记", "Note"))
            .toolbar {
                if removable {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(marked?.note.isEmpty == false ? "取消划线和批注" : "取消划线", role: .destructive) { marking.remove(marked?.ids ?? [id], from: page); dismiss() }.foregroundStyle(Color.tone(.warm))
                    }
                }
                ToolbarItem(placement: .confirmationAction) { Button(label("完成", "Done")) { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
        .onAppear {
            page.beginNote(id)
            marked = page.marked(madeAs: made) ?? page.marked(endingWith: id)
            text = highlight?.note ?? ""
            kept = text
            writing = text.isEmpty
        }
        .onChange(of: text) {
            page.setNote(id, text)
            kept = highlight?.note
        }
        // Another device wrote something else meanwhile. Those words stand here now, and what was typed is a note of its own.
        .onChange(of: highlight?.note) { if let note = $1, note != kept { (text, kept) = (note, note) } }
    }

    private var highlight: Highlight? { page.record.highlights.first { $0.id == id } }
}

/// Keeps a note as long as the service takes it. Counted as the service counts, otherwise words would stand here that are not kept.
private struct Limited: ViewModifier {
    @Binding var text: String
    /// The note as it is kept. One that came together from two devices may be too long already.
    let kept: String
    /// The text before the last letters.
    @State private var last = ""
    @State private var place = OwnWindow.Spot()

    func body(content: Content) -> some View {
        content
            .background(OwnWindow(spot: place))
            .onChange(of: kept, initial: true) { last = kept }
            .onChange(of: text) { if text.unicodeScalars.count <= Highlight.noteLimit { last = text } }
            // SwiftUI does not tell whether an input method still puts a word together. To cut then would end it.
            .onReceive(NotificationCenter.default.publisher(for: UITextView.textDidChangeNotification)) { note in
                guard let view = note.object as? UITextView, view.isFirstResponder, view.markedTextRange == nil,
                      let window = place.view?.window, view.window === window else { return }
                let new = view.text ?? "", fit = Highlight.fitting(new, after: last)
                last = fit
                guard fit != new else { return }
                // The view takes them out itself, so the cursor stays where the person writes.
                let same = String(String.UnicodeScalarView(zip(fit.unicodeScalars, new.unicodeScalars).prefix { $0 == $1 }.map(\.0))).utf16.count
                if let start = view.position(from: view.beginningOfDocument, offset: same), let end = view.position(from: start, offset: new.utf16.count - fit.utf16.count),
                   let more = view.textRange(from: start, to: end) {
                    view.replace(more, withText: "")
                    // After a paste the system moves the cursor once more, past letters that are gone.
                    let left = view.text
                    DispatchQueue.main.async { if view.text == left, view.markedTextRange == nil { view.selectedRange = NSRange(location: same, length: 0) } }
                }
            }
    }
}

/// Tells which window this is. Every window has a text view of its own that is being written in, and only the note may be cut.
private struct OwnWindow: UIViewRepresentable {
    final class Spot { weak var view: UIView? }
    let spot: Spot

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        spot.view = view
        return view
    }
    func updateUIView(_ view: UIView, context: Context) { spot.view = view }
}

/// A note for a whole paragraph. It lives on the service, so it is saved with a tap, and the words stay here until that worked.
private struct MarkEditor: View {
    @ReadingLanguage private var label
    @Environment(\.sparkMargin) private var margin
    let page: ReaderPage
    let mark: ReadingMark
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var size
    @State private var text = ""
    @State private var deleting = false
    /// What was typed for a note that has changed since.
    @State private var left: String?

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                if !size.isAccessibilitySize, let quote = page.quote(of: mark) {
                    Text(simplified: quote).lineLimit(4).foregroundStyle(Color.tone(.muted))
                }
                TextEditor(text: $text)
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .background(Color.tone(.soft), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .accessibilityLabel("批注").modifier(Limited(text: $text, kept: mark.note))
                if let problem = page.markProblem { Text(simplified: problem).font(.callout).foregroundStyle(Color.tone(.warm)) }
                if let left {
                    Text(simplified: "这条批注或原文后来改过。你上次没保存的是：" + left).font(.callout).foregroundStyle(Color.tone(.warm)).lineLimit(4).textSelection(.enabled)
                    Button("换成上次写的") { (text, self.left) = (left, nil) }.buttonStyle(RoomyButton())
                }
                Button(label("删除批注", "Delete note"), role: .destructive) { deleting = true }.buttonStyle(RoomyButton()).foregroundStyle(Color.tone(.warm))
            }
            .foregroundStyle(Color.tone(.ink))
            .padding(margin)
            .background(Color.tone(.paper))
            .disabled(page.savingMark)
            .smallTitle(label("段落批注", "Paragraph note"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(label("取消", "Cancel")) { page.keepUnsaved(nil, for: mark); dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if page.savingMark { ProgressView() } else { Button(label("保存", "Save")) { save(words) }.disabled(words.isEmpty || words == mark.note || words.unicodeScalars.count > Highlight.noteLimit) }
                }
            }
            .confirmationDialog("删除这条批注？", isPresented: $deleting, titleVisibility: .visible) {
                Button(label("删除", "Delete"), role: .destructive) { save("") }
            } message: { Text("所有设备上都不再显示，不能恢复。") }
        }
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled(words != mark.note)
        .onAppear {
            let typed = page.unsavedNote(mark)
            text = typed.flatMap { $0.fits ? $0.words : nil } ?? mark.note
            left = typed.flatMap { $0.fits ? nil : $0.words }
            page.forgetMarkProblem()
        }
        .onChange(of: text) {
            // The words of the last time stay until they are used or given up.
            if left == nil || words != mark.note { page.keepUnsaved(words == mark.note ? nil : text, for: mark) }
        }
    }

    private var words: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func save(_ note: String) { Task { if await page.change(mark, to: note) { page.keepUnsaved(nil, for: mark); dismiss() } } }
}
