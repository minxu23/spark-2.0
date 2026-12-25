import SparkCore
import SparkMobile
import SwiftUI

/// Below the last paragraph: what stays from the article, and the way to its notes. As in Spark 1.0.
struct ReadingEnd: View {
    let page: ReaderPage
    let openNotes: () -> Void
    /// Only for the library of this phone, which has a model of its own.
    let ask: (() -> Void)?
    @State private var writing = false
    @State private var tagging = false

    var body: some View {
        let record = page.record, all = record.highlights.isEmpty ? [] : page.marked, marks = all.count, notes = all.count { !$0.note.isEmpty }
        VStack(alignment: .leading, spacing: 12) {
            Color.tone(.rule).frame(height: 1).accessibilityHidden(true)
            Button { writing = true } label: {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(record.reflection.isEmpty ? "写读后感" : "读后感").fontWeight(.semibold)
                        Spacer()
                        if !record.reflection.isEmpty { Text("改").foregroundStyle(Color.tone(.accent)) }
                    }
                    Text(simplified: record.reflection.isEmpty ? "这篇读完，最想记住的是什么" : record.reflection)
                        .foregroundStyle(Color.tone(record.reflection.isEmpty ? .muted : .ink)).multilineTextAlignment(.leading)
                }
                .foregroundStyle(Color.tone(.ink))
                .frame(maxWidth: .infinity, alignment: .leading).padding(16)
                .background(Color.tone(.soft), in: RoundedRectangle(cornerRadius: 14))
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            if page.canTag {
                Button { tagging = true } label: {
                    HStack(alignment: .firstTextBaseline) {
                        Text("标签").foregroundStyle(Color.tone(.ink))
                        Spacer(minLength: 16)
                        Text(verbatim: record.tags.isEmpty ? "加标签" : record.tags.joined(separator: "、")).foregroundStyle(Color.tone(record.tags.isEmpty ? .accent : .muted)).multilineTextAlignment(.trailing)
                    }
                }
                .buttonStyle(RoomyButton()).accessibilityHint("改这一篇的标签")
            }
            if let ask { Button("追问这一篇", action: ask).buttonStyle(RoomyButton()) }
            if marks > 0 {
                Button(action: openNotes) {
                    HStack {
                        Text("这篇的笔记").foregroundStyle(Color.tone(.ink))
                        Spacer()
                        Text(notes > 0 ? "\(marks) 处划线，\(notes) 条笔记" : "\(marks) 处划线").foregroundStyle(Color.tone(.muted))
                    }
                }
                .buttonStyle(RoomyButton())
            }
        }
        .font(.callout)
        .padding(.top, 36)
        .sheet(isPresented: $writing) { ReflectionEditor(page: page) }
        .sheet(isPresented: $tagging) { if let connection = page.library { TagSheet(connection: connection, article: page.item.key) } }
    }
}

/// Every change is kept at once, so closing the sheet loses nothing.
private struct ReflectionEditor: View {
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
                    .background(Color.tone(.soft), in: RoundedRectangle(cornerRadius: 14))
                    .accessibilityLabel("读后感")
                if let problem = page.notesProblem { Note(text: problem) }
                if page.canSync, text.unicodeScalars.count > ReaderPage.reflectionLimit {
                    Note(text: "超过 \(ReaderPage.reflectionLimit) 字的读后感只留在这台设备上。")
                }
            }
            .foregroundStyle(Color.tone(.ink))
            .padding(21)
            .background(Color.tone(.paper))
            .navigationTitle("读后感").navigationBarTitleDisplayMode(.inline)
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
                HStack(spacing: 14) {
                    Text(undo.removed.isEmpty ? "已划线" : "已删除划线")
                    Button("撤销") {
                        if undo.removed.isEmpty { page.removeHighlights(undo.highlights) } else { for old in undo.removed { page.putBack(old) } }
                        marking.undo = nil
                    }
                    .fontWeight(.semibold).frame(minWidth: 44, minHeight: 44).contentShape(.rect)
                }
                .font(.callout).foregroundStyle(Color.tone(.onControl))
                .padding(.horizontal, 18)
                .background(Color.tone(.control), in: Capsule())
                .padding(.bottom, 12)
                .task(id: undo.id) {
                    if spoken { AccessibilityNotification.Announcement(undo.removed.isEmpty ? "已划线，可以撤销" : "已删除划线，可以撤销").post() }
                    guard (try? await Task.sleep(for: .seconds(spoken ? 15 : 5))) != nil else { return }
                    if marking.undo?.id == undo.id { marking.undo = nil }
                }
            }
        }
    }
}
