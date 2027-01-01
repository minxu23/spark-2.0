import SparkCore
import SparkMobile
import SwiftUI

/// Every article with highlights, notes or thoughts.
struct NotedPage: View {
    let connection: Connection
    @Environment(\.sparkMargin) private var margin
    @Environment(Place.self) private var place
    @Environment(\.horizontalSizeClass) private var width
    @State private var onlyRemarked = true
    @State private var back: LookBack?
    /// What a phone knows about each article by itself. Empty where only a service keeps them.
    @State private var notes = [ShelfItem.Key: ArticleNotes]()
    @State private var opened: ReaderPage?
    @State private var article: Chosen?
    @State private var work = RowWork()
    @State private var shown: UUID?

    private struct Chosen: Hashable {
        let item: ShelfItem
        static func == (one: Self, other: Self) -> Bool { one.item.key == other.item.key }
        func hash(into hasher: inout Hasher) { hasher.combine(item.key) }
    }

    var body: some View {
        let list = connection.list(ShelfFilter(list: .notes))
        let rows = list.items.map { connection.merged($0) }.map { ($0, connection.jottings($0)) }.filter { !onlyRemarked || $0.1.hasWords }
        let said = (back?.quotes ?? []).filter { !$0.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        List {
            if !said.isEmpty { remembered(said).linedRow(margin: margin) }
            head(count(rows.count, more: list.hasMore)).listRowInsets(EdgeInsets(top: 12, leading: margin, bottom: 1, trailing: margin)).listRowSeparator(.hidden).listRowBackground(PageRowGround())
            if let problem = list.problem { Note(text: problem, action: ("重试", { Task { await list.reload() } })).plainRow(margin: margin) }
            ForEach(rows, id: \.0.key) { item, jottings in
                Button {
                    if notes[item.key] == nil { opened = connection.page(item) } else { article = Chosen(item: item) }
                } label: { entry(item, jottings) }
                .buttonStyle(.plain)
                .linedRow(isLast: item.key == rows.last?.0.key, margin: margin)
                .modifier(ItemActions(connection: connection, item: item, work: work, choosesMany: false))
            }
            if list.hasMore, list.problem == nil {
                HStack { Spacer(); ProgressView(); Spacer() }.plainRow(margin: margin).id(list.items.count).onAppear { Task { await list.loadMore() } }
            }
            if list.loaded, rows.isEmpty, !list.hasMore { Note(text: onlyRemarked ? "暂无批注。" : "暂无笔记。阅读时选中文字，可以划线和写批注。").plainRow(margin: margin) }
        }
        .pageList().centred().solidTop()
        .modifier(RowQuestions(connection: connection, work: work, items: list.items))
        .besidePages(.notes, search: "搜索读书笔记") { place.search(ShelfFilter(list: .notes), isPhone: width == .compact) }
        .navigationDestination(item: $opened) { ReaderView(page: $0) }
        .navigationDestination(item: $article) { ArticleNotesPage(connection: connection, item: $0.item).pageBar() }
        .task(id: connection.stamp) {
            // Not with every letter of a note.
            if list.loaded { try? await Task.sleep(for: .milliseconds(400)) }
            guard !Task.isCancelled else { return }
            await list.reload()
            await connection.facets.load()
            if let all = await connection.articleNotes() { notes = Dictionary(all.map { ($0.article, $0) }) { first, _ in first } }
            if let new = await connection.lookBack() { back = new }
        }
    }

    /// As many as the rows will be, also while more of them are still to come.
    private func count(_ loaded: Int, more: Bool) -> Int? {
        if !onlyRemarked { return connection.count(of: ShelfFilter(list: .notes)) ?? (more ? nil : loaded) }
        if !more { return loaded }
        return notes.isEmpty ? nil : notes.values.count { $0.remarks > 0 || !$0.reflection.isEmpty }
    }

    /// One of the sentences something was written about, to come across again. Set like the rows below it.
    private func remembered(_ all: [LookBack.Quote]) -> some View {
        let at = all.firstIndex { $0.mark == shown } ?? 0, one = all[at]
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("我批注过的一句").lettered(.meta).foregroundStyle(Color.tone(.muted))
                Spacer(minLength: 8)
                if all.count > 1 {
                    Button("换一条") { shown = all[(at + 1) % all.count].mark }
                        .buttonStyle(.plain).lettered(.meta).fontWeight(.semibold).foregroundStyle(Color.tone(.accent))
                        .padding(.vertical, 12).contentShape(.rect).padding(.vertical, -12)
                }
            }
            Button { opened = connection.page(of: one) } label: {
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: Self.words(one)).font(.passage(16)).lineSpacing(6).foregroundStyle(Color.tone(.ink)).lineLimit(3).quotedLettering()
                    Text(simplified: one.note.replacing("\n", with: " ")).lettered(.summary).foregroundStyle(Color.tone(.muted)).lineLimit(2).padding(.top, ArticleListSpacing.summary)
                    RowFacts(one.title).padding(.top, ArticleListSpacing.metadata)
                }
                .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
            }
            .buttonStyle(.plain).padding(.top, 8).accessibilityHint("打开这一处")
        }
    }

    static func words(_ quote: LookBack.Quote) -> String {
        (QuoteMarkup.isMarked(quote.words) ? QuoteMarkup.plain(quote.words) : quote.words).replacing("\n", with: " ")
    }

    private func head(_ count: Int?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(onlyRemarked ? "有批注的文章" : "有划线的文章").lettered(.section).foregroundStyle(Color.tone(.ink)).accessibilityAddTraits(.isHeader)
            if let count { Text("\(count.words)篇").lettered(.meta).foregroundStyle(Color.tone(.muted)) }
            Spacer(minLength: 0)
            Menu {
                Picker("显示", selection: $onlyRemarked) {
                    Text("全部").tag(false)
                    Text("有批注").tag(true)
                }
            } label: {
                HStack(spacing: 4) {
                    Text(onlyRemarked ? "有批注" : "全部")
                    Image(systemName: "chevron.down").imageScale(.small).accessibilityHidden(true)
                }
                .lettered(.action).foregroundStyle(Color.tone(.accent)).frame(minWidth: 44, minHeight: 44, alignment: .trailing).contentShape(.rect)
            }
        }
    }

    private func entry(_ item: ShelfItem, _ jottings: Jottings) -> some View {
        let known = notes[item.key]
        // What was written after reading, else the first note, else the first words that were marked.
        let line = known.map { one in
            !one.reflection.isEmpty ? one.reflection : one.quotes.first { !$0.note.isEmpty }?.note ?? one.quotes.first.map(Self.words) ?? ""
        } ?? ""
        let facts = known.map { one in
            [one.reflection.isEmpty ? nil : "读后感", one.quotes.isEmpty ? nil : "\(one.quotes.count.words)处划线", one.remarks > 0 ? "\(one.remarks.words)条批注" : nil]
                .compactMap(\.self).joined(separator: "，")
        } ?? jottings.description
        // The same letters and distances as `ItemRow`, so that the notes and the reports look alike.
        return VStack(alignment: .leading, spacing: 0) {
            Text(simplified: item.title).lettered(.title).fontWeight(.semibold).foregroundStyle(Color.tone(.ink)).lineLimit(2)
            if !line.isEmpty { Text(simplified: line.replacing("\n", with: " ")).lettered(.summary).foregroundStyle(Color.tone(.muted)).lineLimit(2).padding(.top, ArticleListSpacing.summary) }
            RowFacts(facts, known?.latest.map(\.noteWords) ?? "").padding(.top, ArticleListSpacing.metadata)
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
    }
}

/// What was marked and written about one article.
struct ArticleNotesPage: View {
    let connection: Connection
    @Environment(\.sparkMargin) private var margin
    let item: ShelfItem
    @State private var page: ReaderPage?
    @State private var notes: ArticleNotes?
    @State private var opened: ReaderPage?
    @State private var writing = false
    @State private var onlyRemarked = false
    @State private var noting: Noting?
    @State private var marking = Marking()
    @State private var edits = 0

    private struct Noting: Identifiable {
        let page: ReaderPage
        let id: UUID
    }

    var body: some View {
        let all = notes?.quotes ?? [], quotes = all.filter { !onlyRemarked || !$0.note.isEmpty }
        let kept = page?.record.reflection ?? "", reflection = kept.isEmpty ? notes?.reflection ?? "" : kept
        List {
            Group {
                VStack(alignment: .leading, spacing: 6) {
                    Text(simplified: item.title).lettered(.articleName).foregroundStyle(Color.tone(.ink)).accessibilityAddTraits(.isHeader)
                    Text(simplified: facts).lettered(.byline).foregroundStyle(Color.tone(.muted))
                }
                .padding(.top, 6)
                HStack(spacing: 20) {
                    ShareLink(item: shared(reflection)) { Text("复制或分享") }
                    Button("打开原文") { opened = connection.page(item) }
                    Spacer(minLength: 0)
                }
                .buttonStyle(.borderless).lettered(.action).tint(Color.tone(.accent)).frame(minHeight: 44).padding(.top, 8)
                written(reflection).padding(.top, 8)
                if !all.isEmpty {
                    HStack(spacing: 18) {
                        Text("划线和批注").lettered(.byline).foregroundStyle(Color.tone(.muted)).accessibilityAddTraits(.isHeader)
                        Spacer(minLength: 0)
                        if all.contains(where: { !$0.note.isEmpty }) {
                            choice("全部", false)
                            choice("有批注", true)
                        }
                    }
                    .frame(minHeight: 44).padding(.top, 21)
                }
            }
            .listRowInsets(EdgeInsets(top: 0, leading: margin, bottom: 0, trailing: margin)).listRowSeparator(.hidden).listRowBackground(PageRowGround())
            ForEach(quotes) { quote in
                passage(quote, isLast: quote.id == quotes.last?.id)
                    .listRowInsets(EdgeInsets(top: 0, leading: margin, bottom: 0, trailing: margin)).listRowSeparator(.hidden).listRowBackground(PageRowGround())
            }
        }
        .pageList().centred().solidTop()
        .smallTitle("读书笔记")
        .subPage()
        .navigationDestination(item: $opened) { ReaderView(page: $0) }
        .sheet(isPresented: $writing, onDismiss: { edits += 1 }) { if let page { ReflectionEditor(page: page) } }
        .sheet(item: $noting, onDismiss: { edits += 1 }) { NoteEditor(page: $0.page, id: $0.id, made: [], marking: marking, removable: false) }
        .task(id: [connection.stamp.hashValue, edits]) {
            if page == nil { page = connection.page(item) }
            guard let all = await connection.articleNotes(), !Task.isCancelled else { return }
            notes = all.first { $0.article == item.key }
        }
    }

    private var facts: String {
        let from = [item.source, item.category].compactMap { $0 }.first { !$0.isEmpty }
        var parts = [from, Date(timeIntervalSince1970: Double(item.updated)).noteWords].compactMap { $0 }
        if let notes {
            parts.append("\(notes.quotes.count.words)处划线")
            if notes.remarks > 0 { parts.append("\(notes.remarks.words)条批注") }
        }
        return parts.joined(separator: "，")
    }

    /// As 「导出笔记」 writes them.
    private func shared(_ reflection: String) -> String {
        var parts = ["# " + item.title]
        if !reflection.isEmpty { parts.append(reflection) }
        for quote in notes?.quotes ?? [] {
            if !quote.words.isEmpty { parts.append("> " + quote.words.replacing("\n", with: "\n> ")) }
            if !quote.note.isEmpty { parts.append(quote.note) }
        }
        return parts.joined(separator: "\n\n") + "\n"
    }

    @ViewBuilder private func written(_ reflection: String) -> some View {
        if reflection.isEmpty {
            Button { writing = true } label: {
                HStack(spacing: 11) {
                    Image(systemName: "pencil").font(.body).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 0) {
                        Text("写读后感").lettered(.reflectionName)
                        Text("这篇读完，最想记住的是什么").lettered(.byline).foregroundStyle(Color.tone(.muted))
                    }
                    Spacer(minLength: 0)
                }
                .foregroundStyle(Color.tone(.ink)).padding(.horizontal, 15).padding(.vertical, 14).contentShape(.rect)
                .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.tone(.accent), style: StrokeStyle(lineWidth: 1, dash: [4, 3])) }
            }
            .buttonStyle(.plain)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("读后感").lettered(.byline).foregroundStyle(Color.tone(.muted))
                    Spacer(minLength: 8)
                    Button("改") { writing = true }.buttonStyle(.borderless).lettered(.action).tint(Color.tone(.accent)).frame(minWidth: 44, minHeight: 36, alignment: .trailing)
                }
                Text(simplified: reflection).font(.passage(16)).lineSpacing(9).foregroundStyle(Color.tone(.ink)).padding(.top, 4)
            }
            .noteBox()
        }
    }

    private func passage(_ quote: LookBack.Quote, isLast: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { opened = connection.page(of: quote) } label: {
                Text(simplified: quote.words.isEmpty ? "找不到这处原文" : QuoteMarkup.isMarked(quote.words) ? QuoteMarkup.plain(quote.words) : quote.words)
                    .font(.passage(15.5)).lineSpacing(9).foregroundStyle(Color.tone(.ink))
                    .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
            }
            .buttonStyle(.plain).accessibilityHint("打开这一处")
            if !quote.note.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "pencil").font(.footnote.weight(.semibold)).foregroundStyle(Color.tone(.accent)).accessibilityLabel("批注")
                    Text(simplified: quote.note).font(.subheadline).lineSpacing(4).foregroundStyle(Color.tone(.ink))
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 9)
                .background(Color.gray.opacity(0.11), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .contentShape(.rect).onTapGesture { note(quote) }
            }
        }
        .padding(.vertical, 13).frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { if !isLast { Rule() } }
        .contextMenu { Button(quote.note.isEmpty ? "写批注" : "改批注", systemImage: "pencil") { note(quote) } }
    }

    private func note(_ quote: LookBack.Quote) {
        noting = Noting(page: connection.page(of: quote, seeking: false), id: quote.noted)
    }

    private func choice(_ title: String, _ remarked: Bool) -> some View {
        Button(title) { onlyRemarked = remarked }
            .buttonStyle(.borderless).lettered(.action).fontWeight(onlyRemarked == remarked ? .semibold : .regular)
            .tint(Color.tone(onlyRemarked == remarked ? .accent : .muted))
            .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
            .accessibilityAddTraits(onlyRemarked == remarked ? .isSelected : [])
    }
}

private extension Date {
    /// These pages say the day, also for today.
    var noteWords: String { Calendar.current.isDateInToday(self) ? "今天" : listWords }
}
