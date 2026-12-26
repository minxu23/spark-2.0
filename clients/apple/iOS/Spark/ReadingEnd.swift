import SparkCore
import SparkMobile
import SwiftUI

/// Below the last paragraph: what stays from the article, and the way to its notes.
struct ReadingEnd: View {
    let page: ReaderPage
    let openNotes: () -> Void
    let openTags: () -> Void
    /// Only for the library of this phone, which has a model of its own.
    let ask: (() -> Void)?
    @State private var writing = false
    @Environment(\.dynamicTypeSize) private var size
    @ScaledMetric(relativeTo: .subheadline) private var quoteSize: CGFloat = 14.5

    /// More of them would push away what follows.
    private static let shown = 6

    var body: some View {
        let record = page.record, all = record.highlights.isEmpty ? [] : page.marked, notes = all.count { !$0.note.isEmpty }
        VStack(alignment: .leading, spacing: 0) {
            if record.reflection.isEmpty { line("写读后感") { writing = true } } else {
                Button { writing = true } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .firstTextBaseline) { title("读后感"); Spacer(); Text("修改").font(.subheadline.weight(.medium)).foregroundStyle(Color.tone(.accent)) }
                        Text(simplified: record.reflection).lettered(.readTitle).foregroundStyle(Color.tone(.ink))
                    }
                    .entry()
                }
                .buttonStyle(.plain)
            }
            if !all.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    Button(action: openNotes) {
                        aside {
                            title("笔记").frame(maxWidth: .infinity, alignment: .leading)
                            Text(notes > 0 ? "\(all.count) 处划线，\(notes) 条批注" : "\(all.count) 处划线").font(.meta).foregroundStyle(Color.tone(.muted))
                        }
                        .frame(minHeight: 44).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    ForEach(all.prefix(Self.shown)) { one in
                        Button { if let spot = page.spots[one.id] { page.go(to: one.last.section, block: spot.path[0]) } else { openNotes() } } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(simplified: one.quote ?? "找不到这处原文").font(one.quote == nil ? nil : .passage(quoteSize)).lettered(.summary).foregroundStyle(Color.tone(.ink)).lineLimit(4)
                                if !one.note.isEmpty { Text(simplified: one.note).lettered(.summary).foregroundStyle(Color.tone(.muted)).lineLimit(3) }
                            }
                            .multilineTextAlignment(.leading).padding(.vertical, 10)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
                        }
                        .buttonStyle(.plain).accessibilityHint("到这一处")
                    }
                    if all.count > Self.shown { Button("全部 \(all.count) 处", action: openNotes).buttonStyle(RoomyButton()).font(.subheadline) }
                }
                .entry()
            }
            if page.canTag { line("标签", record.tags.isEmpty ? "加标签" : record.tags.joined(separator: "、"), run: openTags).accessibilityHint("改这一篇的标签") }
            if let ask { line("追问这一篇", run: ask) }
            Color.tone(.rule).frame(height: 1).accessibilityHidden(true)
        }
        .padding(.top, 36)
        .sheet(isPresented: $writing) { ReflectionEditor(page: page) }
    }

    /// Large letters go below each other.
    private var aside: AnyLayout { size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12)) }

    private func title(_ text: String) -> some View { Text(text).lettered(.section).foregroundStyle(Color.tone(.ink)).accessibilityAddTraits(.isHeader) }

    private func line(_ title: String, _ detail: String = "", run: @escaping () -> Void) -> some View {
        Button(action: run) {
            HStack(spacing: 12) {
                aside {
                    Text(title).lettered(.readTitle).foregroundStyle(Color.tone(.ink)).layoutPriority(1)
                    if !detail.isEmpty { Text(simplified: detail).lettered(.summary).foregroundStyle(Color.tone(.muted)).multilineTextAlignment(size.isAccessibilitySize ? .leading : .trailing).frame(maxWidth: .infinity, alignment: size.isAccessibilitySize ? .leading : .trailing) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color.tone(.muted)).accessibilityHidden(true)
            }
            .entry()
        }
        .buttonStyle(.plain)
    }
}

private extension View {
    /// One entry of the end, under its line.
    func entry() -> some View {
        multilineTextAlignment(.leading).padding(.vertical, 12).frame(maxWidth: .infinity, minHeight: 56, alignment: .leading).contentShape(.rect)
            .overlay(alignment: .top) { Color.tone(.rule).frame(height: 1) }
    }
}

/// What to read next. The contents lead straight to it.
struct RelatedRows: View {
    let kin: [Kin]
    let open: (ShelfItem) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("相关推荐").lettered(.section).foregroundStyle(Color.tone(.ink)).padding(.top, 28).padding(.bottom, 4).accessibilityAddTraits(.isHeader)
            ForEach(kin) { one in
                Button { open(one.item) } label: {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(verbatim: one.item.title).lettered(.title).foregroundStyle(Color.tone(.ink)).lineLimit(3)
                        Text(simplified: "同样涉及" + one.words.joined(separator: "、")).lettered(.summary).foregroundStyle(Color.tone(.muted)).padding(.top, 3)
                        Text(simplified: facts(one.item)).lettered(.meta).foregroundStyle(Color.tone(.muted)).padding(.top, 6)
                    }
                    .multilineTextAlignment(.leading).padding(.top, 13).padding(.bottom, 14)
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .overlay(alignment: .bottom) { Color.tone(.rule).frame(height: 1) }
            }
        }
    }

    private func facts(_ item: ShelfItem) -> String {
        var seen = Set<String>()
        return [item.category ?? "", item.source ?? "", ReaderPage.day(item.updated)].filter { !$0.isEmpty && seen.insert($0).inserted }.joined(separator: "，")
    }
}

/// Every change is kept at once, so closing the sheet loses nothing.
struct ReflectionEditor: View {
    let page: ReaderPage
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                TextEditor(text: $text)
                    .focused($focused).modifier(Written(page: page, isWriting: focused))
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .background(Color.tone(.soft), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .accessibilityLabel("读后感")
                if let problem = page.notesProblem { Note(text: problem) }
                if page.canSync, text.unicodeScalars.count > ReaderPage.reflectionLimit {
                    Note(text: "超过 \(ReaderPage.reflectionLimit) 字的读后感只留在这台设备上。")
                }
            }
            .foregroundStyle(Color.tone(.ink))
            .padding(21)
            .background(Color.tone(.paper))
            .smallTitle("读后感")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .onAppear { (text, focused) = (page.record.reflection, true) }
        .onChange(of: text) { page.setReflection(text) }
        // Another device may add to it meanwhile.
        .onChange(of: page.record.reflection) { if $1 != text { text = $1 } }
    }
}

/// A moment to take back a highlight, or its removal.
struct UndoBar: ViewModifier {
    let page: ReaderPage
    let marking: Marking
    @Environment(\.accessibilityVoiceOverEnabled) private var spoken

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if let undo = marking.undo {
                UndoToast(text: undo.removed.isEmpty ? "已划线" : "已取消划线") {
                    if undo.removed.isEmpty { page.removeHighlights(undo.highlights) } else { for old in undo.removed { page.putBack(old) } }
                    marking.undo = nil
                }
                .task(id: undo.id) {
                    if spoken { AccessibilityNotification.Announcement(undo.removed.isEmpty ? "已划线，可以撤销" : "已取消划线，可以撤销").post() }
                    guard (try? await Task.sleep(for: .seconds(spoken ? 15 : 5))) != nil else { return }
                    if marking.undo?.id == undo.id { marking.undo = nil }
                }
            }
        }
    }
}
