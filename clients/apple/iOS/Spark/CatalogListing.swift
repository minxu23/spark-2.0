import PDFKit
import SparkCore
import SparkMobile
import SwiftUI

struct CatalogListing: View {
    let connection: Connection
    let list: ShelfList
    let work: RowWork
    var accepts: (ShelfItem) -> Bool = { _ in true }
    @Environment(CatalogState.self) private var catalog
    @Environment(Place.self) private var place
    @Environment(\.locale) private var locale
    @Environment(\.sparkMargin) private var margin
    @State private var checked = [PDFKey: PDFAttachment]()
    @Environment(CatalogTimeline.self) private var timeline
    @State private var checking = false
    @State private var pdfRetry = 0

    private enum PDFAttachment: Equatable { case present(Int), absent, unavailable }
    private struct PDFKey: Hashable {
        let item: ShelfItem.Key
        let rev: Int
        init(_ row: ShelfItem) { (item, rev) = (row.key, row.rev) }
    }
    private struct PDFRequest: Equatable {
        let mode: CatalogPDFScope
        let keys: [PDFKey]
        let retry: Int
    }
    private var options: CatalogState.Options { catalog.options(list.base.category) }
    private var papers: Bool { list.base.category == "论文" }
    private var mode: CatalogPDFScope { papers ? options.pdf : .all }

    private func isVisible(_ item: ShelfItem) -> Bool {
        accepts(item) && !connection.isHidden(item, on: list.base.list) && !connection.isHidden(item, on: list.filter.list)
            && options.includes(connection.merged(item), in: list.base.category)
    }

    private var documents: [ShelfItem] {
        var rows = list.items
        if list.loaded, list.query.isEmpty, list.filter == list.base, let local = connection.local[list.base.list], !local.isEmpty {
            let keys = Set(rows.map(\.key))
            rows += local.filter { !keys.contains($0.key) }
        }
        let current = options
        let base = list.base, filter = list.filter
        if base.list == .all && filter.list == .all && !current.opened && current.year == nil && current.month == nil {
            return rows.filter(accepts).map(connection.merged)
        }
        return rows.filter(isVisible).map(connection.merged)
    }

    private var notes: [ShelfItem] {
        guard !list.noted.isEmpty else { return [] }
        let keys = Set(list.items.map(\.key))
        return list.noted.filter { !keys.contains($0.key) && isVisible($0) }.map(connection.merged)
    }

    var body: some View {
        let documents = documents
        let notes = notes
        let shown = documents.filter(matchesPDF)
        let shownNotes = notes.filter(matchesPDF)
        let scans = papers ? (documents + notes).filter { $0.kind == .doc } : []
        let folds = list.base == ShelfFilter() && list.filter == list.base && list.query.isEmpty && options.year == nil && options.month == nil && !options.opened && work.picked == nil
        let rows = folds ? connection.fold(shown) : shown
        let visibleScans = mode == .all ? [] : scans
        let entries = rows.map { CatalogTimeline.Entry(key: $0.key, time: list.moment(of: $0)) }
        let ready = (mode == .all || !checking) && list.loaded && !list.hasMore && list.problem == nil && !list.isCut && !list.searching
        let localIndex = list.canIndexLocally && list.loaded && list.hasMore && list.problem == nil
        let request = PDFRequest(mode: mode, keys: visibleScans.map(PDFKey.init), retry: pdfRetry)
        let tally = documentTally(shown.count + shownNotes.count)
        let formats = formatTallies(scans)
        let failedPDF = mode != .all && scans.contains { checked[PDFKey($0)] == .unavailable }
        return listBody(rows, shownNotes, folds: folds, localIndex: localIndex, failedPDF: failedPDF)
            .modifier(CatalogScroll(entries: entries, complete: ready,
                                    scope: .init(query: list.query, filter: list.filter, order: list.order, options: options)))
            .task(id: localIndex) {
                if localIndex { await list.indexCatalog() }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .modifier(NoIndicatorByTheRail())
            .modifier(RowQuestions(connection: connection, work: work, items: shown + shownNotes))
            .refreshable {
                retryPDF()
                if connection.isLocal { await connection.refreshGuests() }
                await list.reload()
                await connection.facets.load()
            }
            .onChange(of: connection.guests?.service.id) {
                work.picked = nil
                retryPDF()
            }
            .task(id: request) { await resolvePDF(visibleScans) }
            .onChange(of: tally, initial: true) { _, value in catalog.documentTallies[list.base] = value }
            .onChange(of: formats, initial: true) { _, value in
                if papers { catalog.attachmentTallies = value }
            }
    }

    private func listBody(_ rows: [ShelfItem], _ shownNotes: [ShelfItem], folds: Bool,
                          localIndex: Bool, failedPDF: Bool) -> some View {
        List {
            if let problem = list.problem {
                Note(text: problem, action: (words("重试", "Retry"), { Task { await list.reload() } })).catalogRow(margin, separated: false)
            }
            ForEach(rows, id: \.key) { item in
                let isLast = item.key == rows.last?.key
                VStack(spacing: 0) {
                    if folds, connection.isFolded(item) {
                        FoldedRow(connection: connection, item: item, isLast: isLast, margin: margin)
                    } else {
                        row(item)
                    }
                }
                .background(CatalogAnchor(timeline: timeline, key: item.key, time: list.moment(of: item)))
                .catalogRow(margin, separated: !isLast)
            }
            if !shownNotes.isEmpty {
                TitledSection {
                    ForEach(shownNotes, id: \.key) { item in
                        row(item).catalogRow(margin, separated: item.key != shownNotes.last?.key)
                    }
                } header: {
                    Text(words("这台设备上的笔记", "Notes on this device"))
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color.tone(.muted))
                        .accessibilityAddTraits(.isHeader)
                        .padding(.top, 10)
                        .padding(.bottom, 4)
                        .catalogRow(margin, separated: false)
                }
            }
            if list.query.isEmpty, list.base == ShelfFilter(), case let savedGuests = list.visibleOffline(connection.savedOfGuests), !savedGuests.isEmpty {
                TitledSection {
                    ForEach(savedGuests, id: \.key) { entry in
                        Button { place.shelf = entry.key.away } label: {
                            Text(verbatim: entry.title).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        }
                        .buttonStyle(.plain).catalogRow(margin, separated: entry.key != savedGuests.last?.key)
                    }
                } header: {
                    Text(words("云端离线可读", "Cloud materials available offline"))
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color.tone(.muted))
                        .accessibilityAddTraits(.isHeader)
                        .padding(.top, 10)
                        .padding(.bottom, 4)
                        .catalogRow(margin, separated: false)
                }
            }
            if list.problem != nil, list.query.isEmpty, case let savedLocal = list.visibleOffline(connection.offline.entries), !savedLocal.isEmpty {
                TitledSection {
                    ForEach(savedLocal, id: \.key) { entry in
                        Button { place.shelf = entry.key } label: {
                            Text(verbatim: entry.title).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        }
                        .buttonStyle(.plain).catalogRow(margin, separated: entry.key != savedLocal.last?.key)
                    }
                } header: {
                    Text(words("离线可读", "Available offline"))
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color.tone(.muted))
                        .accessibilityAddTraits(.isHeader)
                        .padding(.top, 10)
                        .padding(.bottom, 4)
                        .catalogRow(margin, separated: false)
                }
            }
            if list.isCut || list.unlisted > 0 {
                Text(words("仅显示部分结果，请增加关键词缩小范围。", "Some results are omitted. Refine your search."))
                    .font(.footnote).foregroundStyle(Color.tone(.muted)).catalogRow(margin, separated: false)
            }
            if list.loading || list.searching || mode != .all && checking {
                ProgressView().frame(maxWidth: .infinity, minHeight: 44).catalogRow(margin, separated: false)
                    .accessibilityLabel(words("正在读取", "Loading"))
            }
            if list.hasMore, !localIndex, list.problem == nil {
                ProgressView().frame(maxWidth: .infinity, minHeight: 44)
                    .catalogRow(margin, separated: false)
                    .task(id: list.items.last?.key) { await loadNext() }
            }
            if failedPDF && !checking {
                Note(text: words("部分附件暂时无法核实。", "Some attachments could not be verified."),
                     action: (words("重试", "Retry"), { retryPDF() })).catalogRow(margin, separated: false)
            }
            if list.loaded, list.problem == nil, !list.hasMore, !list.searching, !list.loading, !checking, rows.isEmpty, shownNotes.isEmpty {
                Note(text: emptyMessage).catalogRow(margin, separated: false)
            }
        }
    }

    private func documentTally(_ count: Int) -> String? {
        guard list.loaded, !list.loading, list.problem == nil else { return nil }
        let unfiltered = list.filter == list.base && list.query.isEmpty && options.year == nil && options.month == nil
            && !options.opened && mode == .all && options.scope == .all && options.topic == nil
        let facets = connection.facets.value
        let total: Int? = if !unfiltered { nil }
        // The library total also counts media summaries. Count only visible documents.
        else if list.base == ShelfFilter() { nil }
        else if list.base == ShelfFilter(category: list.base.category) {
            facets?.categories.first { $0.name == list.base.category }?.count
        } else { nil }
        let number = (total ?? count).formatted() + (total == nil && (list.hasMore || list.isCut) ? "+" : "")
        return words("\(number) 篇", "\(number) materials")
    }

    private func formatTallies(_ rows: [ShelfItem]) -> [CatalogPDFScope: String] {
        guard papers, list.loaded else { return [:] }
        let exact = !list.hasMore && !list.isCut && list.problem == nil
        let categoryTotal = list.filter == list.base && list.query.isEmpty && options.year == nil && options.month == nil && !options.opened
            ? connection.facets.value?.categories.first { $0.name == "论文" }?.count : nil
        let checkedRows = rows.compactMap { checked[PDFKey($0)] }
        let withPDF = checkedRows.count { if case .present = $0 { true } else { false } }
        let text = checkedRows.count { $0 == .absent }
        let verified = exact && (withPDF + text == rows.count)
        var result: [CatalogPDFScope: String] = [.all: (categoryTotal ?? rows.count).formatted() + (categoryTotal == nil && !exact ? "+" : "")]
        if verified || withPDF > 0 { result[.withPDF] = withPDF.formatted() + (verified ? "" : "+") }
        if verified || text > 0 { result[.text] = text.formatted() + (verified ? "" : "+") }
        return result
    }

    private var emptyMessage: String {
        if !list.query.isEmpty { return words("没有搜索结果，试试其他关键词。", "No results. Try different keywords.") }
        if list.base != list.filter || mode != .all || options.year != nil || options.month != nil || options.opened || options.scope != .all || options.topic != nil {
            return words("没有符合条件的资料，请清除筛选或调整范围。", "No matching materials. Clear or change the filters.")
        }
        if list.base == ShelfFilter() { return words("书架还是空的，用加号收录第一篇资料。", "Use the plus button to add your first material.") }
        return words("这里还没有资料，可切换到全部资料。", "No materials here yet. Try All materials.")
    }

    private func loadNext() async {
        try? await Task.sleep(for: .milliseconds(150))
        guard !Task.isCancelled else { return }
        await list.loadMore()
    }

    private func row(_ item: ShelfItem) -> some View {
        let attachment = checked[PDFKey(item)]
        let pages: Int? = if case .present(let pages) = attachment { pages } else { nil }
        let canCheckOriginal = papers && work.picked == nil && (pages != nil || attachment == .unavailable)
        return CatalogArticleRow(
            connection: connection, item: item, timestamp: list.moment(of: item), hit: list.hits[item.key], pdf: canCheckOriginal,
            pages: pages, textOnly: attachment == .absent, work: work
        ) { original in
            let reader = connection.page(item)
            if !list.query.isEmpty, !original { reader.seek(list.query, list.hits[item.key]) }
            catalog.original = original ? item.key : nil
            place.shelf = item.key
        }
        .task(id: PDFRequest(mode: mode, keys: [PDFKey(item)], retry: pdfRetry)) {
            if papers && mode == .all && item.kind == .doc { await resolvePDF([item]) }
        }
    }

    private func matchesPDF(_ item: ShelfItem) -> Bool {
        switch mode {
        case .all: return true
        case .withPDF:
            if case .present = checked[PDFKey(item)] { return true }
            return false
        case .text: return checked[PDFKey(item)] == .absent
        }
    }

    private func resolvePDF(_ rows: [ShelfItem]) async {
        // Each visible paper may carry a large PDF. Bound the number of
        // outstanding attachments even when cells are rapidly recycled.
        while checking {
            do { try await Task.sleep(for: .milliseconds(60)) } catch { return }
        }
        guard !Task.isCancelled, rows.contains(where: { checked[PDFKey($0)] == nil }) else { return }
        checking = true
        defer { checking = false }
        for item in rows where checked[PDFKey(item)] == nil {
            guard !Task.isCancelled else { return }
            let value: PDFAttachment
            do {
                guard let host = connection.host(item.key) else { continue }
                let attachments = try await host.client.attachments(of: item.id, revision: item.rev)
                guard connection.host(item.key) === host, !Task.isCancelled else { return }
                let files = attachments.files.keys.filter { $0.lowercased().hasSuffix(".pdf") }.sorted()
                let counts = files.lazy.compactMap { name -> Int? in
                    guard let data = attachments.files[name], let file = PDFDocument(data: data),
                          !file.isLocked, file.pageCount > 0 else { return nil }
                    return file.pageCount
                }
                if let count = counts.first { value = .present(count) }
                else { value = files.isEmpty && attachments.damaged == 0 ? .absent : .unavailable }
            } catch {
                value = .unavailable
            }
            guard !Task.isCancelled else { return }
            checked[PDFKey(item)] = value
        }
    }

    private func retryPDF() {
        checked.removeAll()
        pdfRetry += 1
    }

    static func year(_ item: ShelfItem) -> Int {
        Calendar.current.component(.year, from: Date(timeIntervalSince1970: Double(item.published ?? item.updated)))
    }

    private func words(_ zh: String, _ en: String) -> String { catalogWords(locale, zh, en) }
}

struct CatalogArticleRow: View {
    let connection: Connection
    let item: ShelfItem
    var timestamp: Int?
    var hit: ShelfHit?
    var pdf = false
    var pages: Int?
    var textOnly = false
    var compact = false
    let work: RowWork
    let open: (Bool) -> Void
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.sparkForm) private var form
    @ScaledMetric(relativeTo: .headline) private var titleSize = 16.5

    var body: some View {
        let picked = work.picked?.contains(item.key) == true
        HStack(alignment: .center, spacing: 9) {
            Button {
                if work.picked != nil { work.toggle(item.key) }
                else { open(false) }
            } label: {
                HStack(spacing: 10) {
                    details
                    if work.picked != nil {
                        Image(systemName: picked ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(Color.tone(picked ? .accent : .muted))
                            .accessibilityHidden(true)
                    } else if compact && item.starred == true {
                        Image(systemName: "star.fill").font(.footnote).foregroundStyle(Color.sparkStar)
                            .accessibilityLabel(catalogWords(locale, "已星标", "Starred"))
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(picked ? .isSelected : [])
            .accessibilityIdentifier("catalog.article")
            if pdf {
                Button { open(true) } label: {
                    HStack(spacing: 4) {
                        Text("PDF").font(.subheadline.weight(.semibold))
                        Image(systemName: "chevron.right").font(.caption2)
                    }
                    .foregroundStyle(Color.tone(.accent)).frame(minWidth: 44, minHeight: 44)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(catalogWords(locale, "查看 PDF 原页，" + item.title, "View PDF, " + item.title))
                .accessibilityIdentifier("catalog.paper.pdf")
            }
        }
        .padding(.top, followsToday ? ArticleListSpacing.top : 15)
        .padding(.bottom, followsToday ? ArticleListSpacing.bottom : 15)
        .modifier(ItemActions(connection: connection, item: item, work: work,
                              choosesMany: true))
    }

    // Keep the compact directory and the other form factors unchanged.
    private var followsToday: Bool { form == .duo && !compact }

    private var details: some View {
        VStack(alignment: .leading, spacing: followsToday ? 0 : 5) {
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Text(verbatim: item.title)
                    .catalogText(.title, followsToday: followsToday, fallback: .system(size: titleSize, weight: .semibold))
                    .foregroundStyle(Color.tone(.ink))
                    .lineLimit(size.isAccessibilitySize ? nil : item.category == "论文" && form != .pad ? 3 : 2)
                    .layoutPriority(1)
                Spacer(minLength: 0)
                if !compact, timestamp == nil, let date = dateLabel {
                    Text(date).catalogText(.meta, followsToday: followsToday, fallback: .footnote)
                        .foregroundStyle(Color.tone(.muted)).fixedSize()
                }
            }
            if compact {
                if let metadata = compactMetadata {
                    Text(verbatim: metadata).font(.footnote).foregroundStyle(Color.tone(.muted))
                }
            } else {
                HStack(spacing: 7) {
                    if let category = item.category, !category.isEmpty {
                        Text(ShelfFilter(category: category).catalogTitle(locale)).foregroundStyle(Color.tone(.accent))
                    }
                    if let away = item.away {
                        Text(away == .shared ? catalogWords(locale, "与我分享", "Shared with me") : catalogWords(locale, "云端", "Cloud"))
                    }
                    if let source = item.source, !source.isEmpty { Text(verbatim: source).lineLimit(1) }
                    if let pages { Text(catalogWords(locale, "PDF · \(pages) 页", "PDF · \(pages) pages")).lineLimit(1) }
                    else if textOnly { Text(catalogWords(locale, "仅文字", "Text only")).lineLimit(1) }
                    if let timestamp, timestamp > 0 {
                        Spacer(minLength: 0)
                        Text(verbatim: Self.calendarLabel(timestamp)).monospacedDigit().fixedSize()
                    }
                    if item.starred == true {
                        Image(systemName: "star.fill").foregroundStyle(Color.sparkStar).accessibilityLabel(catalogWords(locale, "已星标", "Starred"))
                    }
                    if item.later == true {
                        Image(systemName: "bookmark.fill").foregroundStyle(Color.tone(.signal)).accessibilityLabel(catalogWords(locale, "稍后再读", "Read later"))
                    }
                }
                .catalogText(.meta, followsToday: followsToday, fallback: .footnote)
                .foregroundStyle(Color.tone(.muted))
                .padding(.top, followsToday ? ArticleListSpacing.metadata : 0)
            }
            if let summary = hit?.excerpt ?? (compact ? nil : item.summary), !summary.isEmpty {
                Text(verbatim: summary)
                    .catalogText(.summary, followsToday: followsToday, fallback: .subheadline)
                    .foregroundStyle(Color.tone(.muted))
                    .lineLimit(size.isAccessibilitySize ? nil : 2)
                    .padding(.top, followsToday ? ArticleListSpacing.summary : 0)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var compactMetadata: String? {
        var parts = [String]()
        if let track = item.track, !track.isEmpty { parts.append(track) }
        if let number = item.number {
            let value = String(format: "%02d", number)
            parts.append(item.category == "播客" ? catalogWords(locale, "第 \(value) 期", "Episode \(value)") : value)
        }
        if item.category != "会议" || parts.isEmpty, let date = dateLabel { parts.append(date) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private static func calendarLabel(_ seconds: Int) -> String {
        let calendar = Calendar(identifier: .gregorian)
        let date = Date(timeIntervalSince1970: Double(seconds))
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        let prefix = calendar.isDate(date, equalTo: .now, toGranularity: .year) ? "" : "\(parts.year ?? 0) / "
        return prefix + String(format: "%02d / %02d", parts.month ?? 0, parts.day ?? 0)
    }

    private var dateLabel: String? {
        let seconds = item.published ?? item.updated
        guard seconds > 0 else { return nil }
        let calendar = Calendar.current
        let timestamp = Date(timeIntervalSince1970: Double(seconds))
        if calendar.isDateInToday(timestamp) { return timestamp.formatted(.dateTime.hour().minute().locale(locale)) }
        if calendar.isDateInYesterday(timestamp) { return catalogWords(locale, "昨天", "Yesterday") }
        if calendar.isDate(timestamp, equalTo: .now, toGranularity: .year) {
            return timestamp.formatted(.dateTime.month(.twoDigits).day().locale(locale))
        }
        return timestamp.formatted(.dateTime.year(.twoDigits).month(.twoDigits).day().locale(locale))
    }
}

extension View {
    @ViewBuilder fileprivate func catalogText(_ role: Lettering, followsToday: Bool, fallback: Font) -> some View {
        if followsToday { lettered(role) } else { font(fallback) }
    }

    func catalogRow(_ margin: CGFloat, separated: Bool = true) -> some View {
        listRowInsets(EdgeInsets(top: 0, leading: margin, bottom: 0, trailing: margin))
            .listRowSeparator(.hidden, edges: .all)
            .listRowBackground(Color.tone(.paper).overlay(alignment: .bottom) {
                if separated { Rule().padding(.horizontal, margin) }
            })
    }
}
