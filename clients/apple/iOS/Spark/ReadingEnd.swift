import SparkCore
import SparkMobile
import SwiftUI

/// Below the last paragraph: what stays from the article, and the way to its notes. As in Spark 1.0.
struct ReadingEnd: View {
    let page: ReaderPage
    let openNotes: () -> Void
    @State private var writing = false

    var body: some View {
        let record = page.record, marks = record.highlights.count, notes = record.highlights.count { !$0.note.isEmpty }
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
                    .focused($focused)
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
                    Text(undo.removed == nil ? "已划线" : "已删除划线")
                    Button("撤销") {
                        if let old = undo.removed { page.putBack(old) } else { page.removeHighlight(undo.highlight) }
                        marking.undo = nil
                    }
                    .fontWeight(.semibold).frame(minWidth: 44, minHeight: 44).contentShape(.rect)
                }
                .font(.callout).foregroundStyle(Color.tone(.onControl))
                .padding(.horizontal, 18)
                .background(Color.tone(.control), in: Capsule())
                .padding(.bottom, 12)
                .task(id: undo.id) {
                    if spoken { AccessibilityNotification.Announcement(undo.removed == nil ? "已划线，可以撤销" : "已删除划线，可以撤销").post() }
                    guard (try? await Task.sleep(for: .seconds(spoken ? 15 : 5))) != nil else { return }
                    if marking.undo?.id == undo.id { marking.undo = nil }
                }
            }
        }
    }
}

/// Star and later without opening the article.
struct ItemActions: ViewModifier {
    let connection: Connection
    let item: ShelfItem

    func body(content: Content) -> some View {
        let starred = item.starred == true, later = item.later == true, read = item.read == true
        content
            .swipeActions(edge: .leading) {
                Button(starred ? "取消星标" : "星标", image: .star) { connection.set(.starred, !starred, of: item) }.tint(Color.tone(.control))
            }
            .swipeActions(edge: .trailing) {
                Button(later ? "移出稍后再读" : "稍后再读", image: .later) { connection.set(.later, !later, of: item) }.tint(Color.tone(.control))
            }
            .contextMenu {
                Button(starred ? "取消星标" : "加星标") { connection.set(.starred, !starred, of: item) }
                Button(later ? "移出稍后再读" : "稍后再读") { connection.set(.later, !later, of: item) }
                Button(read ? "标为未读" : "标为已读") { connection.set(.read, !read, of: item) }
            }
    }
}
