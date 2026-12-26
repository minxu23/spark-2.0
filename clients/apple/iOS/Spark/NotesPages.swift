import SparkCore
import SparkMobile
import SwiftUI

/// Every article with highlights, notes or thoughts.
struct NotedPage: View {
    let connection: Connection
    @Environment(Place.self) private var place
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.hasRail) private var hasRail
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

    /// Beside a rail or a column a Duo has more room above the card of its own.
    private var cardTop: CGFloat { UIDevice.current.userInterfaceIdiom == .pad ? 6 : hasRail || place.showsColumn ? 0 : 20 }

    var body: some View {
        let list = connection.list(ShelfFilter(list: .notes))
        let rows = list.items.map { connection.merged($0) }.map { ($0, connection.jottings($0)) }.filter { !onlyRemarked || $0.1.hasWords }
        let said = (back?.quotes ?? []).filter { !$0.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        List {
            if !said.isEmpty { card(said).listRowInsets(EdgeInsets(top: cardTop, leading: 21, bottom: 4, trailing: 21)).listRowSeparator(.hidden).listRowBackground(PageRowGround()) }
            head(count(rows.count, more: list.hasMore)).listRowInsets(EdgeInsets(top: 10, leading: 21, bottom: 1, trailing: 21)).listRowSeparator(.hidden).listRowBackground(PageRowGround())
            if let problem = list.problem { Note(text: problem, action: ("重试", { Task { await list.reload() } })).plainRow() }
            ForEach(rows, id: \.0.key) { item, jottings in
                Button {
                    if notes[item.key] == nil { opened = connection.page(item) } else { article = Chosen(item: item) }
                } label: { entry(item, jottings) }
                .buttonStyle(.plain).selectionDisabled()
                .listRowInsets(EdgeInsets(top: 5, leading: 21, bottom: 5, trailing: 21)).listRowSeparator(.hidden).listRowBackground(PageRowGround())
                .modifier(ItemActions(connection: connection, item: item, work: work, choosesMany: false))
            }
            if list.hasMore, list.problem == nil {
                HStack { Spacer(); ProgressView(); Spacer() }.plainRow().id(list.items.count).onAppear { Task { await list.loadMore() } }
            }
            if list.loaded, rows.isEmpty, !list.hasMore { Note(text: onlyRemarked ? "暂无批注。" : "暂无笔记。阅读时选中文字，可以划线和写批注。").plainRow() }
        }
        .pageList().centred().solidTop()
        .modifier(RowQuestions(connection: connection, work: work, items: list.items))
        .besidePages(.notes, search: "搜索读书笔记") { place.search(ShelfFilter(list: .notes), isPhone: width == .compact) }
        .navigationDestination(item: $opened) { ReaderView(page: $0) }
        .navigationDestination(item: $article) { ArticleNotesPage(connection: connection, item: $0.item) }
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

    /// One of the sentences something was written about, to come across again.
    private func card(_ all: [LookBack.Quote]) -> some View {
        let at = all.firstIndex { $0.mark == shown } ?? 0, one = all[at]
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("我批注过的一句").lettered(.meta)
                Spacer(minLength: 8)
                if all.count > 1 { Button("换一条") { shown = all[(at + 1) % all.count].mark }.buttonStyle(.plain).lettered(.meta).fontWeight(.semibold).foregroundStyle(.white) }
            }
            Button { opened = connection.page(of: one) } label: {
                VStack(alignment: .leading, spacing: 0) {
                    Text(simplified: Self.words(one)).lettered(.noteQuote).foregroundStyle(.white).lineLimit(3)
                    Text(simplified: one.note.replacing("\n", with: " ")).lettered(.noteSaid).lineLimit(1).padding(.top, 6)
                    Text(simplified: one.title).lettered(.noteFrom).lineLimit(1).padding(.top, 12)
                }
                .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
            }
            .buttonStyle(.plain).padding(.top, 34).accessibilityHint("打开这一处")
            Spacer(minLength: 0)
        }
        .foregroundStyle(.white.opacity(0.8))
        .padding(.horizontal, 20).padding(.vertical, 18)
        .frame(maxWidth: .infinity, minHeight: 212, alignment: .topLeading)
        .background { ZStack { Color.noteCard; TopLight() }.clipShape(RoundedRectangle(cornerRadius: BlueTopMeasure.radius, style: .continuous)) }
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }

    static func words(_ quote: LookBack.Quote) -> String {
        (QuoteMarkup.isMarked(quote.words) ? QuoteMarkup.plain(quote.words) : quote.words).replacing("\n", with: " ")
    }

    private func head(_ count: Int?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(onlyRemarked ? "有批注的文章" : "有划线的文章").lettered(.listName).foregroundStyle(Color.tone(.ink)).accessibilityAddTraits(.isHeader)
            if let count { Text("\(count.words)篇").lettered(.byline).foregroundStyle(Color.tone(.muted)) }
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
        return VStack(alignment: .leading, spacing: 0) {
            Text(simplified: item.title).lettered(.cardTitle).lineLimit(2)
            if !line.isEmpty { Text(simplified: line.replacing("\n", with: " ")).lettered(.excerpt).lineLimit(2).padding(.top, 6) }
            HStack(spacing: 8) {
                if known?.reflection.isEmpty == false {
                    Text("读后感").font(.caption2.weight(.semibold)).foregroundStyle(Color.tone(.accent))
                        .padding(.horizontal, 7).padding(.vertical, 2).background(Color.gray.opacity(0.13), in: Capsule())
                }
                Text(simplified: known.map { one in
                    one.remarks > 0 ? "\(one.quotes.count.words)处划线，\(one.remarks.words)条批注" : "\(one.quotes.count.words)处划线"
                } ?? jottings.description)
                Spacer(minLength: 0)
                if let date = known?.latest { Text(date.noteWords) }
            }
            .lettered(.fine).foregroundStyle(Color.tone(.muted)).padding(.top, 9)
        }
        .foregroundStyle(Color.tone(.ink)).multilineTextAlignment(.leading)
        .noteBox()
    }
}

/// What was marked and written about one article.
struct ArticleNotesPage: View {
    let connection: Connection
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
            .listRowInsets(EdgeInsets(top: 0, leading: 21, bottom: 0, trailing: 21)).listRowSeparator(.hidden).listRowBackground(PageRowGround())
            ForEach(quotes) { quote in
                passage(quote)
                    .listRowInsets(EdgeInsets(top: 0, leading: 21, bottom: 0, trailing: 21)).listRowSeparator(.hidden).listRowBackground(PageRowGround())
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

    private func passage(_ quote: LookBack.Quote) -> some View {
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
        .overlay(alignment: .bottom) { Color.tone(.rule).frame(height: 1) }
        .contextMenu { Button(quote.note.isEmpty ? "写批注" : "改批注", systemImage: "pencil") { note(quote) } }
    }

    private func note(_ quote: LookBack.Quote) {
        noting = Noting(page: connection.page(of: quote, seeking: false), id: quote.mark)
    }

    private func choice(_ title: String, _ remarked: Bool) -> some View {
        Button(title) { onlyRemarked = remarked }
            .buttonStyle(.borderless).lettered(.action).fontWeight(onlyRemarked == remarked ? .semibold : .regular)
            .tint(Color.tone(onlyRemarked == remarked ? .accent : .muted))
            .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
            .accessibilityAddTraits(onlyRemarked == remarked ? .isSelected : [])
    }
}

private extension View {
    /// A card with a thin edge, for an article in the list and for what was written after it.
    func noteBox() -> some View {
        frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 15).padding(.vertical, 14)
            .background(Color.noteBox, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.tone(.rule), lineWidth: 1) }
            .contentShape(.rect)
    }
}

private extension Color {
    static var noteBox: Color { Color(UIColor { UIColor(white: 1, alpha: $0.userInterfaceStyle == .dark ? 0.05 : 0.62) }) }
}

private extension Date {
    /// These pages say the day, also for today.
    var noteWords: String { Calendar.current.isDateInToday(self) ? "今天" : listWords }
}

extension Color {
    /// The blue of the accent. In the dark, where the accent is light, it is taken down towards the page.
    static var noteCard: Color {
        Color(UIColor { traits in
            let accent = UIColor.tone(.accent, of: appearance.palette).resolvedColor(with: traits)
            guard traits.userInterfaceStyle == .dark else { return accent }
            var red = 0.0 as CGFloat, green = red, blue = red, alpha = red
            accent.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
            func mixed(_ one: CGFloat, _ under: CGFloat) -> CGFloat { one * 0.55 + under / 255 * 0.45 }
            return UIColor(red: mixed(red, 16), green: mixed(green, 18), blue: mixed(blue, 22), alpha: 1)
        })
    }
}
