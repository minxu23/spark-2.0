import SparkCore
import SparkMobile
import SwiftUI

/// The notes of one article: exact highlights, and the paragraph notes that Mac and Web write.
struct NotesPanel: View {
    let page: ReaderPage
    /// A sheet covers the article, so it leaves once a note is followed.
    let follow: () -> Void
    @Environment(Marking.self) private var marking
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
            if let problem = page.notesProblem { Note(text: problem).plainRow() }
            if !all.isEmpty {
                HStack(spacing: 24) {
                    Button(copied ? "已复制" : "复制全部笔记") {
                        UIPasteboard.general.string = all
                        copied = true
                    }
                    ShareLink("分享", item: all)
                }
                .buttonStyle(RoomyButton()).font(.callout).labelStyle(.titleOnly).plainRow()
                .onChange(of: all) { copied = false }
            }
            Section {
                TextField("读完有什么想法？", text: $reflection, axis: .vertical).lineLimit(2...12)
                    .foregroundStyle(Color.tone(.ink)).frame(minHeight: 44)
                    .focused($writing).modifier(Written(page: page, isWriting: writing))
                    .onChange(of: reflection) { page.setReflection(reflection) }
                    // Another device may add to it while the panel is open.
                    .onChange(of: page.record.reflection) { if $1 != reflection { reflection = $1 } }
                    .plainRow()
                if page.canSync, reflection.unicodeScalars.count > ReaderPage.reflectionLimit {
                    Note(text: "超过 \(ReaderPage.reflectionLimit) 字的读后感只留在这台设备上。").plainRow()
                }
            } header: {
                SectionTitle("读后感", detail: page.canSync ? "在 Mac 和网页版显示为备注" : page.record.isShared ? "同步已关闭" : "仅本机")
            }
            Section {
                if own.isEmpty { Note(text: "在正文里选中文字，就能划线或写批注。").plainRow() }
                ForEach(own) { marked in
                    let highlight = marked.last, spot = page.spots[marked.id]
                    row(quote: marked.quote, note: highlight.note,
                        remark: marked.parts.lazy.compactMap { remark($0, page.spots[$0.id]) }.first) {
                        if let spot { page.go(to: highlight.section, block: spot.path[0]); followed = highlight.id; follow() } else { marking.note = .init(id: highlight.id) }
                    }
                    .swipeActions {
                        Button("删除", role: .destructive) { marking.remove(marked.ids, from: page) }.tint(.red)
                        Button("编辑") { marking.note = .init(id: highlight.id) }.tint(Color.tone(.swipe))
                    }
                    .contextMenu {
                        if page.moved.contains(highlight.id) { Button("确认新位置") { page.confirmPlace(highlight.id) } }
                        Button("编辑批注") { marking.note = .init(id: highlight.id) }
                        Button("删除", role: .destructive) { marking.remove(marked.ids, from: page) }
                    }
                    if followed == highlight.id {
                        Button(highlight.note.isEmpty ? "写批注" : "改批注") { marking.note = .init(id: highlight.id) }.buttonStyle(RoomyButton()).font(.callout).plainRow()
                    }
                    if page.moved.contains(highlight.id) {
                        Button("位置对，就放在这里") { page.confirmPlace(highlight.id) }.buttonStyle(RoomyButton()).font(.callout).plainRow()
                    }
                }
            } header: {
                SectionTitle("划线与笔记", detail: page.canSync ? page.record.waits ? "等待同步" : "" : page.record.isShared ? "同步已关闭" : "仅本机")
            }
            if !others.isEmpty {
                Section {
                    ForEach(Array(others.enumerated()), id: \.offset) { _, mark in
                        if page.canEditMarks {
                            row(quote: page.quote(of: mark), note: mark.note, remark: nil) { page.go(to: mark); follow() }
                                .swipeActions { Button("编辑") { editing = .init(mark: mark) }.tint(Color.tone(.swipe)) }
                                .contextMenu { Button("编辑或删除") { editing = .init(mark: mark) } }
                                .accessibilityAction(named: "编辑") { editing = .init(mark: mark) }
                        } else {
                            row(quote: page.quote(of: mark), note: mark.note, remark: nil) { page.go(to: mark); follow() }
                        }
                    }
                } header: {
                    SectionTitle("段落批注", detail: page.canEditMarks ? "来自 Mac 和网页版" : "只读")
                }
            }
            if let earlier = page.earlier, !earlier.items.isEmpty {
                Section {
                    if let problem = page.markProblem { Note(text: problem).plainRow() }
                    ForEach(earlier.items) { note in former(note) }
                    if earlier.more { Note(text: "还有更多，处理完这些再显示。").plainRow() }
                } header: {
                    SectionTitle("改稿前的批注", detail: "请核对")
                }
            }
        }
        .pageList()
        .onAppear { reflection = page.record.reflection }
        .sheet(item: $editing) { MarkEditor(page: page, mark: $0.mark) }
        .confirmationDialog("丢弃这条批注？", isPresented: Binding(get: { discarding != nil }, set: { if !$0 { discarding = nil } }),
                            titleVisibility: .visible, presenting: discarding) { note in
            Button("丢弃", role: .destructive) { Task { _ = await page.discard(note) } }
        } message: { note in
            Text(verbatim: note.note.isEmpty ? "所有设备上都不再显示，不能恢复。" : "「\(note.note.prefix(60))」会从所有设备上消失，不能恢复。")
        }
    }

    /// A note whose paragraph was edited. Nothing moves by itself: the person puts it back or lets it go.
    private func former(_ note: EarlierNotes.Item) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if !note.note.isEmpty { Text(simplified: note.note).font(.noteText).foregroundStyle(Color.tone(.ink)).textSelection(.enabled) }
            if let quote = note.quote {
                Text(simplified: ArticleText.plain(quote)).lineLimit(4).modifier(Quoted())
            }
            HStack(spacing: 24) {
                if note.places.count == 1, let place = note.places.first {
                    Button("放回原段") { Task { _ = await page.putBack(note, at: place, in: note.section) } }.fontWeight(.medium)
                } else if note.places.count > 1 {
                    Menu("放回…") {
                        ForEach(note.places, id: \.self) { place in
                            Button("第 \(place + 1) 段") { Task { _ = await page.putBack(note, at: place, in: note.section) } }
                        }
                    }
                } else {
                    // Asked when it is tapped, because the panel does not follow the scrolling.
                    Button("放到正在读的这一段") {
                        guard let here = page.paragraph else { return }
                        Task { _ = await page.putBack(note, at: here, in: page.section) }
                    }
                }
                Button("丢弃", role: .destructive) { discarding = note }.foregroundStyle(Color.tone(.warm))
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
        Button(action: open) {
            VStack(alignment: .leading, spacing: 6) {
                // The person's own words first. The passage under them says what they are about.
                if !note.isEmpty { Text(simplified: note).font(.noteText).foregroundStyle(Color.tone(.ink)) }
                if let quote { Text(simplified: quote).lineLimit(4).modifier(Quoted()) }
                if let remark { Text(remark).font(.meta).foregroundStyle(Color.tone(.warm)) }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .plainRow()
    }
}

private extension Font {
    /// 16 at the usual size, like the body of a list.
    static let noteText = Font.system(.callout)
}

/// The passage under a note: 14 at the usual size.
private struct Quoted: ViewModifier {
    @ScaledMetric(relativeTo: .footnote) private var size: CGFloat = 14
    func body(content: Content) -> some View { content.font(.system(size: size)).foregroundStyle(Color.tone(.muted)) }
}

/// One note. Every change is kept at once, so closing the sheet loses nothing.
struct NoteEditor: View {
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

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                // Very large letters need the room for the note.
                if !size.isAccessibilitySize, let quote = (marked ?? page.marked(endingWith: id))?.quote ?? highlight?.quote {
                    ScrollView { Text(simplified: quote).foregroundStyle(Color.tone(.muted)).frame(maxWidth: .infinity, alignment: .leading) }
                        .frame(maxHeight: 110).fixedSize(horizontal: false, vertical: true)
                }
                if highlight?.doubled == true { Text("另一台设备也改过这条。这里是那台设备写的，你写的另存成了一条。").font(.meta).foregroundStyle(Color.tone(.warm)) }
                TextEditor(text: $text)
                    .focused($writing).modifier(Written(page: page, isWriting: writing)).modifier(Limited(text: $text, kept: kept ?? ""))
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .background(Color.tone(.soft), in: RoundedRectangle(cornerRadius: 14))
                    .accessibilityLabel("笔记")
                HStack {
                    if let problem = page.notesProblem { Text(simplified: problem).foregroundStyle(Color.tone(.warm)) }
                    Spacer()
                    if text.unicodeScalars.count > Highlight.noteLimit - 200 { Text("\(text.unicodeScalars.count)/\(Highlight.noteLimit)").monospacedDigit() }
                }
                .font(.meta).foregroundStyle(Color.tone(.muted))
            }
            .foregroundStyle(Color.tone(.ink))
            .padding(21)
            .background(Color.tone(.paper))
            .smallTitle("笔记")
            .toolbar {
                if removable {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(marked?.note.isEmpty == false ? "取消划线和批注" : "取消划线", role: .destructive) { marking.remove(marked?.ids ?? [id], from: page); dismiss() }.foregroundStyle(Color.tone(.warm))
                    }
                }
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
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
                    .background(Color.tone(.soft), in: RoundedRectangle(cornerRadius: 14))
                    .accessibilityLabel("批注").modifier(Limited(text: $text, kept: mark.note))
                if let problem = page.markProblem { Text(simplified: problem).font(.callout).foregroundStyle(Color.tone(.warm)) }
                if let left {
                    Text(simplified: "这条批注或原文后来改过。你上次没保存的是：" + left).font(.callout).foregroundStyle(Color.tone(.warm)).lineLimit(4).textSelection(.enabled)
                    Button("换成上次写的") { (text, self.left) = (left, nil) }.buttonStyle(RoomyButton())
                }
                Button("删除批注", role: .destructive) { deleting = true }.buttonStyle(RoomyButton()).foregroundStyle(Color.tone(.warm))
            }
            .foregroundStyle(Color.tone(.ink))
            .padding(21)
            .background(Color.tone(.paper))
            .disabled(page.savingMark)
            .smallTitle("段落批注")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { page.keepUnsaved(nil, for: mark); dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if page.savingMark { ProgressView() } else { Button("保存") { save(words) }.disabled(words.isEmpty || words == mark.note || words.unicodeScalars.count > Highlight.noteLimit) }
                }
            }
            .confirmationDialog("删除这条批注？", isPresented: $deleting, titleVisibility: .visible) {
                Button("删除", role: .destructive) { save("") }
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
