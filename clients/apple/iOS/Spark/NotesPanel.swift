import SparkCore
import SparkMobile
import SwiftUI

/// The notes of one article: those of this phone, and those that other devices sent to the service.
struct NotesPanel: View {
    let page: ReaderPage
    /// A sheet covers the article, so it leaves once a note is followed.
    let follow: () -> Void
    @Environment(Marking.self) private var marking
    @State private var reflection = ""

    var body: some View {
        let own = sorted, others = page.document?.marks ?? []
        List {
            if let problem = page.notesProblem { Note(text: problem).plainRow() }
            Section {
                TextField("读完有什么想法？", text: $reflection, axis: .vertical).lineLimit(2...12)
                    .foregroundStyle(Color.tone(.ink)).frame(minHeight: 44)
                    .onChange(of: reflection) { page.setReflection(reflection) }
                    .plainRow()
            } header: {
                SectionTitle("读后感")
            }
            Section {
                if own.isEmpty { Note(text: "在正文里选中文字，就能划线或写笔记。").plainRow() }
                ForEach(own) { highlight in
                    let spot = page.spots[highlight.id]
                    row(quote: spot?.quote ?? highlight.quote, note: highlight.note,
                        lost: spot == nil ? "原文已经改动，没有找到这一处。" : nil) {
                        if let spot { page.go(to: highlight.section, block: spot.path[0]); follow() } else { marking.note = .init(id: highlight.id) }
                    }
                    .swipeActions {
                        Button("删除", role: .destructive) { page.removeHighlight(highlight.id) }
                        Button("编辑") { marking.note = .init(id: highlight.id) }.tint(Color.tone(.control))
                    }
                    .contextMenu {
                        Button("编辑笔记") { marking.note = .init(id: highlight.id) }
                        Button("删除", role: .destructive) { page.removeHighlight(highlight.id) }
                    }
                }
            } header: {
                SectionTitle("划线与笔记", detail: "仅本机")
            }
            if !others.isEmpty {
                Section {
                    ForEach(Array(others.enumerated()), id: \.offset) { _, mark in
                        row(quote: page.quote(of: mark), note: mark.note, lost: nil) { page.go(to: mark); follow() }
                    }
                } header: {
                    SectionTitle("其他设备上的批注", detail: "只读")
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color.tone(.paper))
        .navigationTitle("笔记")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { reflection = page.record.reflection }
    }

    /// In the order of the text. What was not found again comes last.
    private var sorted: [Highlight] {
        func order(_ highlight: Highlight) -> [Int] {
            guard let spot = page.spots[highlight.id] else { return [2] }
            return [highlight.section == .summary ? 0 : 1] + spot.path + [spot.range.lowerBound]
        }
        return page.record.highlights.sorted { order($0).lexicographicallyPrecedes(order($1)) }
    }

    private func row(quote: String?, note: String, lost: String?, open: @escaping () -> Void) -> some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 6) {
                if let quote {
                    Text(verbatim: quote).lineLimit(4).foregroundStyle(Color.tone(.muted))
                        .padding(.leading, 10)
                        .overlay(alignment: .leading) { Color.tone(.mark).frame(width: 3) }
                }
                if !note.isEmpty { Text(verbatim: note).foregroundStyle(Color.tone(.ink)) }
                if let lost { Text(lost).font(.meta).foregroundStyle(Color.tone(.warm)) }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .plainRow()
    }
}

/// One note. Every change is kept at once, so closing the sheet loses nothing.
struct NoteEditor: View {
    let page: ReaderPage
    let id: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @FocusState private var writing: Bool

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                if let quote = page.spots[id]?.quote ?? highlight?.quote {
                    ScrollView { Text(verbatim: quote).foregroundStyle(Color.tone(.muted)).frame(maxWidth: .infinity, alignment: .leading) }
                        .frame(maxHeight: 110).fixedSize(horizontal: false, vertical: true)
                }
                TextEditor(text: $text)
                    .focused($writing)
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .background(Color.tone(.soft), in: RoundedRectangle(cornerRadius: 14))
                    .accessibilityLabel("笔记")
                HStack {
                    if let problem = page.notesProblem { Text(simplified: problem).foregroundStyle(Color.tone(.warm)) }
                    Spacer()
                    if text.count > Highlight.noteLimit - 200 { Text("\(text.count)/\(Highlight.noteLimit)").monospacedDigit() }
                }
                .font(.meta).foregroundStyle(Color.tone(.muted))
            }
            .foregroundStyle(Color.tone(.ink))
            .padding(21)
            .background(Color.tone(.paper))
            .navigationTitle("笔记").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("删除划线", role: .destructive) { page.removeHighlight(id); dismiss() }.foregroundStyle(Color.tone(.warm))
                }
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
        .onAppear {
            text = highlight?.note ?? ""
            writing = text.isEmpty
        }
        .onChange(of: text) {
            if text.count > Highlight.noteLimit { text = String(text.prefix(Highlight.noteLimit)) }
            page.setNote(id, text)
        }
    }

    private var highlight: Highlight? { page.record.highlights.first { $0.id == id } }
}
