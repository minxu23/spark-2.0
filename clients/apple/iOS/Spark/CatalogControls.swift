import SparkCore
import SparkMobile
import SwiftUI

struct CatalogSearch: View {
    @Binding var text: String
    let prompt: String
    @Environment(\.sparkForm) private var form
    var focus: FocusState<Bool>.Binding?
    var accessory: AnyView?
    @Environment(\.locale) private var locale

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: 16))
                .accessibilityHidden(true)
            field
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").frame(width: 44, height: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(catalogWords(locale, "清除搜索", "Clear search"))
            }
            if let accessory { accessory }
        }
        .foregroundStyle(Color.tone(.muted))
        .padding(.leading, form == .pad ? 14 : 10)
        .padding(.trailing, text.isEmpty && accessory == nil ? (form == .pad ? 14 : 10) : 0)
        .frame(minHeight: 46)
        .background(Color.sparkPair(0xFFFDF8, 0x24272D), in: RoundedRectangle(cornerRadius: 13))
        .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Color.tone(.rule)).allowsHitTesting(false))
    }

    private var input: some View {
        TextField(prompt, text: $text, prompt: Text(verbatim: prompt).foregroundStyle(Color.tone(.muted)))
            .font(.subheadline)
            .frame(minHeight: 44)
            .contentShape(.rect)
            .foregroundStyle(Color.tone(.ink))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.search)
            .accessibilityIdentifier("catalog.search")
    }

    @ViewBuilder private var field: some View {
        if let focus { input.focused(focus) }
        else { input }
    }

}

struct CatalogPill: View {
    let title: String
    let selected: Bool
    let tab: Bool
    var padding: CGFloat
    let action: () -> Void
    @Environment(\.sparkForm) private var form
    @ScaledMetric(relativeTo: .subheadline) private var titleSize: CGFloat = 14

    init(_ title: String, selected: Bool, padding: CGFloat = 9, tab: Bool = false, action: @escaping () -> Void) {
        self.tab = tab
        self.title = title
        self.selected = selected
        self.padding = padding
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(verbatim: title)
                .font(.system(size: titleSize, weight: selected ? .semibold : .medium))
                .foregroundStyle(Color.tone(selected ? .accent : .muted))
                .padding(.horizontal, padding)
                .padding(.vertical, 6)
                .background(!tab && selected ? Color.tone(.signal).opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 9))
                .frame(minWidth: tab && form != .duo ? 46 : 44, minHeight: tab ? 46 : 44)
                .overlay(alignment: .bottom) {
                    if tab && selected { Color.tone(.signal).frame(width: 22, height: 2) }
                }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct CatalogFilters: View {
    let connection: Connection
    let list: ShelfList
    let directory: Bool
    @Environment(CatalogState.self) private var catalog
    @Environment(MobileSession.self) private var session
    @Environment(\.sparkForm) private var form
    @Environment(\.locale) private var locale
    @AppStorage("shelf.orders") private var orders = ShelfOrders()
    @Binding var choosingSource: Bool
    @Binding var showingTools: Bool
    let close: () -> Void
    @State private var draft: Draft?
    @State private var sourceQuery = ""
    @State private var customYear = ""
    @State private var enteringYear = false

    private struct Draft {
        var filter: ShelfFilter
        var options: CatalogState.Options
        var order: ShelfOrder
    }

    private var kind: CatalogKind? { CatalogKind(rawValue: list.base.category) }
    private var sources: [ShelfFacets.Count] { connection.facets.value?.sources ?? [] }
    private var current: Draft { draft ?? Draft(filter: list.filter, options: catalog.options(list.base.category), order: orders[list.base]) }
    private var orderAvailable: Bool { connection.isLocal && list.query.isEmpty }
    private var dateAvailable: Bool { kind != .meeting }
    @Environment(\.sparkMargin) private var contentInset
    private var searchInset: CGFloat { form == .pad ? contentInset : contentInset - 10 }
    private var sourceAvailable: Bool { list.base.source.isEmpty && current.filter.owned != .others }
    private var years: [Int] {
        let known = list.items.map(CatalogListing.year)
        return Set(known + [Calendar.current.component(.year, from: .now)] + (current.options.year.map { [$0] } ?? []))
            .sorted(by: >)
    }

    var body: some View {
        VStack(spacing: 0) {
            CatalogModalTitle(
                title: choosingSource ? words("选择来源", "Choose source") : words("筛选与排序", "Filter and sort"),
                close: close, tools: choosingSource ? nil : { showingTools = true }, leadingInset: contentInset
            )
            if choosingSource { sourcePage }
            else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 11) {
                        if list.base.list != .recent { filters }
                        if connection.isLocal, let sync = session.librarySync, sync.isPossible,
                           let service = session.connection?.service.title {
                            LibrarySyncSection(sync: sync, service: service)
                        }
                    }
                    .padding(.horizontal, contentInset).padding(.vertical, 8)
                }
                HStack(spacing: 20) {
                    Button { reset() } label: {
                        Text(words("重置", "Reset"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.tone(.accent))
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    Button(action: apply) {
                        Text(applyTitle).font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .foregroundStyle(Color.sparkPair(0xFFFFFF, 0x111C30))
                            .background(Color.sparkPair(0x1758BB, 0x95BDFF), in: RoundedRectangle(cornerRadius: 13))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, contentInset).padding(.vertical, 10)
            }
        }
        .foregroundStyle(Color.tone(.ink))
        .background(Color.tone(.paper))
        .alert(words("指定年份", "Enter a year"), isPresented: $enteringYear) {
            TextField(words("四位年份", "Four-digit year"), text: $customYear).keyboardType(.numberPad)
            Button(words("取消", "Cancel"), role: .cancel) {}
            Button(words("应用", "Apply")) {
                if let year = Int(customYear), (1900...9999).contains(year) { update { $0.options.year = year } }
            }
        }
    }

    @ViewBuilder private var filters: some View {
        if dateAvailable { dateControls }
        if sourceAvailable { sourceControl }
        if connection.hasLists && list.base.list == .all { readingControls }
        if orderAvailable { sortControls }
        if !connection.isLocal, list.base.source.isEmpty {
            Picker(words("资料权限", "Ownership"), selection: Binding(get: { current.filter.owned }, set: { owned in
                update {
                    $0.filter.owned = owned
                    if owned == .others { $0.filter.source = "" }
                }
            })) {
                Text(words("全部", "All")).tag(ShelfFilter.Owned.all)
                Text(words("我的", "Mine")).tag(ShelfFilter.Owned.mine)
                Text(words("共享给我", "Shared with me")).tag(ShelfFilter.Owned.others)
            }
        }
        if list.base.category == "论文" {
            Picker(words("附件", "Attachments"), selection: Binding(get: { current.options.pdf }, set: { value in
                update { $0.options.pdf = value }
            })) {
                ForEach(CatalogPDFScope.allCases, id: \.self) { Text($0.title(locale)).tag($0) }
            }
        }
        if directory, let kind, kind != .podcast {
            Picker(words("收录范围", "Saved range"), selection: Binding(get: { current.options.scope }, set: { scope in
                update { $0.options.scope = scope }
            })) {
                ForEach(connection.isLocal && kind == .information ? [CatalogScope.all, .subscribed, .unsubscribed, .pinned] : [.all, .pinned], id: \.self) { Text($0.title(locale)).tag($0) }
            }
        }
    }

    private var dateControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            label(words("收录时间", "Date"))
            HStack(spacing: 6) {
                Menu {
                    Button(words("全部年份", "All years")) { update { $0.options.year = nil; $0.options.month = nil } }
                    ForEach(years, id: \.self) { year in
                        Button(String(year)) { update { $0.options.year = year } }
                    }
                    Button(words("指定年份", "Enter a year")) {
                        customYear = current.options.year.map(String.init) ?? ""
                        enteringYear = true
                    }
                } label: {
                    choiceLabel(current.options.year.map { words("\($0) 年", String($0)) } ?? words("全部年份", "All years"), menu: true)
                }
                Menu {
                    Button(words("全年", "All months")) { update { $0.options.month = nil } }
                    ForEach(1...12, id: \.self) { month in
                        Button(monthTitle(month)) { update { $0.options.month = month } }
                    }
                } label: {
                    choiceLabel(current.options.month.map(monthTitle) ?? words("全年", "All months"), menu: true)
                }
            }
        }
    }

    private var sourceControl: some View {
        Button { choosingSource = true } label: {
            HStack {
                Text(words("来源", "Source"))
                Spacer(minLength: 8)
                Text(current.filter.source.isEmpty ? words("全部来源", "All sources") : current.filter.source)
                    .font(.footnote).foregroundStyle(Color.tone(.muted)).lineLimit(1)
                Image(systemName: "chevron.right").font(.caption)
            }
            .font(.subheadline)
            .frame(minHeight: 50)
            .contentShape(.rect)
            .overlay(alignment: .top) { Rule() }
            .overlay(alignment: .bottom) { Rule() }
        }
        .buttonStyle(.plain).accessibilityIdentifier("catalog.filter.source")
    }

    private var readingControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            label(words("阅读状态", "Reading status"))
            HStack(spacing: 6) {
                status(words("不限", "Any"), unread: false, read: false)
                status(words("未打开", "Unread"), unread: true, read: false)
                status(words("已打开", "Read"), unread: false, read: true)
            }
        }
    }

    private var sortControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                label(words("排序", "Sort"))
                Spacer()
                Menu {
                    ForEach([ShelfOrder.published, .name, .unread], id: \.self) { order in
                        Button(order.title) { update { $0.order = order } }
                    }
                } label: {
                    Text([ShelfOrder.newest, .oldest].contains(current.order)
                         ? words("其他排序", "Other sort orders") : current.order.title)
                        .font(.footnote).foregroundStyle(Color.tone(.accent))
                        .frame(minWidth: 44, minHeight: 32, alignment: .trailing)
                        .contentShape(.rect)
                }
            }
            HStack(spacing: 6) {
                order(words("最近优先", "Newest first"), .newest)
                order(words("最早优先", "Oldest first"), .oldest)
            }
        }
    }

    private var sourcePage: some View {
        let shown = sources.filter { sourceQuery.isEmpty || $0.name.localizedStandardContains(sourceQuery) }
        return VStack(alignment: .leading, spacing: 6) {
            Button { choosingSource = false } label: {
                HStack(spacing: 7) {
                    Text(words("返回筛选", "Back to filters"))
                    Image(systemName: "chevron.left").font(.caption2).accessibilityHidden(true)
                }
                .font(.subheadline.weight(.medium))
                .frame(minHeight: 44).contentShape(.rect)
            }
            .buttonStyle(.plain).foregroundStyle(Color.tone(.accent))
            .padding(.horizontal, contentInset)
            CatalogSearch(text: $sourceQuery, prompt: words("搜索来源名称", "Search source names")).padding(.horizontal, searchInset)
            ScrollView {
                LazyVStack(spacing: 0) {
                    sourceOption(words("全部来源", "All sources"), value: "",
                                 count: sources.isEmpty ? nil : words("\(sources.count.formatted()) 个", "\(sources.count.formatted()) sources"), separated: !shown.isEmpty)
                    ForEach(shown, id: \.name) {
                        sourceOption($0.name, value: $0.name, count: words("\($0.count.formatted()) 篇", "\($0.count.formatted()) materials"), separated: $0.name != shown.last?.name)
                    }
                }
                .padding(.horizontal, contentInset)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .task { if connection.facets.value == nil { await connection.facets.load() } }
    }

    private func sourceOption(_ title: String, value: String, count: String?, separated: Bool) -> some View {
        Button {
            update { $0.filter.source = value }
            choosingSource = false
        } label: {
            HStack(spacing: 8) {
                Text(verbatim: title).font(.subheadline.weight(.medium))
                Spacer(minLength: 8)
                if let count { Text(verbatim: count).font(.footnote).foregroundStyle(Color.tone(.muted)) }
                if current.filter.source == value {
                    Image(systemName: "checkmark").font(.footnote)
                        .foregroundStyle(Color.tone(.accent)).accessibilityHidden(true)
                }
            }
            .frame(minHeight: 51).contentShape(.rect).overlay(alignment: .bottom) { if separated { Rule() } }
        }
        .buttonStyle(.plain).accessibilityAddTraits(current.filter.source == value ? .isSelected : [])
    }

    private func label(_ title: String) -> some View {
        Text(verbatim: title).font(.footnote).foregroundStyle(Color.tone(.muted))
    }

    private func choiceLabel(_ title: String, menu: Bool = false, selected: Bool = false) -> some View {
        HStack(spacing: 4) {
            Text(verbatim: title)
            if menu { Image(systemName: "chevron.down").font(.caption2) }
        }
        .font(.subheadline.weight(selected ? .semibold : .medium))
        .foregroundStyle(Color.tone(selected ? .accent : .ink))
        .frame(maxWidth: .infinity, minHeight: 44)
        .background(selected ? Color.tone(.signal).opacity(0.12) : Color.sparkPair(0xFFFEFA, 0x282B31),
                    in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            if selected { RoundedRectangle(cornerRadius: 12).strokeBorder(Color.tone(.signal)).allowsHitTesting(false) }
        }
        .contentShape(.rect)
    }

    private func status(_ title: String, unread: Bool, read: Bool) -> some View {
        let active = (current.filter.list == .unread) == unread && current.options.opened == read
        return Button {
            update {
                $0.filter.list = unread ? .unread : list.base.list
                $0.options.opened = read
            }
        } label: {
            choiceLabel(title, selected: active)
        }
        .buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
    }

    private func order(_ title: String, _ value: ShelfOrder) -> some View {
        Button { update { $0.order = value } } label: {
            choiceLabel(title, selected: current.order == value)
        }
        .buttonStyle(.plain).accessibilityAddTraits(current.order == value ? .isSelected : [])
    }

    private var applyTitle: String {
        let value = current
        guard value.filter == list.filter, list.loaded, !list.loading, !list.hasMore, !list.isCut,
              value.options.pdf == .all, value.options.scope == .all, value.options.topic == nil,
              !directory || !value.options.groups else { return words("查看结果", "Show results") }
        let count = list.items.map(connection.merged).count { value.options.includes($0, in: list.base.category) }
        return words("查看 \(count.formatted()) 篇", "Show \(count.formatted()) materials")
    }

    private func monthTitle(_ month: Int) -> String {
        var calendar = Calendar.current
        calendar.locale = locale
        return calendar.monthSymbols[month - 1]
    }

    private func update(_ change: (inout Draft) -> Void) {
        var value = current
        change(&value)
        draft = value
    }

    private func reset() {
        let existing = current.options
        draft = Draft(filter: list.base, options: .init(groups: existing.groups, query: existing.query), order: .newest)
    }

    private func apply() {
        let value = current
        catalog.update(list.base.category) {
            $0 = value.options
            if directory, value.filter != list.base || value.options.opened ||
                kind != .meeting && (value.options.year != nil || value.options.month != nil) {
                $0.groups = false
            }
        }
        if orderAvailable { orders[list.base] = value.order }
        Task {
            await list.choose(value.filter)
            if orderAvailable, list.order != value.order { await list.reload(order: value.order) }
        }
        close()
    }

    private func words(_ zh: String, _ en: String) -> String { catalogWords(locale, zh, en) }
}

extension View {
    @ViewBuilder func catalogPresentation(in form: SparkForm, height: CGFloat, detents: Set<PresentationDetent>) -> some View {
        if form == .pad, #available(iOS 18, *) {
            self.frame(width: 510, height: height)
                .presentationSizing(.fitted)
                .presentationCornerRadius(23)
                .presentationBackground(Color.tone(.paper))
        } else {
            self.presentationDetents(detents)
                .presentationDragIndicator(.hidden)
                .presentationCornerRadius(23)
                .presentationBackground(Color.tone(.paper))
        }
    }
}

struct CatalogModalTitle: View {
    let title: String
    let close: () -> Void
    var tools: (() -> Void)?
    var leadingInset: CGFloat? = nil
    @Environment(\.sparkMargin) private var margin
    @Environment(\.locale) private var locale

    var body: some View {
        HStack {
            Text(verbatim: title).font(.headline.weight(.semibold)).accessibilityAddTraits(.isHeader)
            Spacer()
            if let tools {
                Button(action: tools) {
                    Image(systemName: "ellipsis").frame(width: 44, height: 44)
                }
                .buttonStyle(.plain).accessibilityLabel(catalogWords(locale, "书架工具", "Library tools"))
            }
            Button(action: close) {
                Image(systemName: "xmark").frame(width: 44, height: 44)
            }
            .buttonStyle(.plain).accessibilityLabel(catalogWords(locale, "关闭", "Close"))
        }
        .padding(.leading, leadingInset ?? margin)
        .padding(.trailing, (leadingInset ?? margin) - 11)
        .padding(.vertical, 5)
    }
}

/// Page only rows already returned by the current filter. The server's opaque
/// cursor remains with ShelfList, including when multiple pages add no matches.
struct CatalogPages {
    static let size = 40
    let current: Int
    let last: Int

    init(_ page: Int, total: Int) {
        last = max(1, (total + Self.size - 1) / Self.size)
        current = max(1, min(page, last))
    }

    func rows<T>(_ items: [T]) -> ArraySlice<T> {
        items.dropFirst((current - 1) * Self.size).prefix(Self.size)
    }
}

struct CatalogPager: View {
    let pages: CatalogPages
    @Binding var page: Int
    @Environment(\.locale) private var locale
    @State private var editing = false
    @State private var number = ""

    var body: some View {
        HStack(spacing: 8) {
            Button { page = pages.current - 1 } label: {
                Image(systemName: "chevron.left").frame(width: 44, height: 44)
            }
            .accessibilityLabel(catalogWords(locale, "上一页", "Previous page"))
            .disabled(pages.current == 1)
            Button {
                number = String(pages.current)
                editing = true
            } label: {
                Text(verbatim: "\(pages.current) / \(pages.last)").monospacedDigit()
                    .frame(minWidth: 64, minHeight: 44)
            }
            .accessibilityLabel(catalogWords(locale, "跳至页码", "Go to page"))
            .accessibilityValue("\(pages.current) / \(pages.last)")
            .alert(catalogWords(locale, "跳至页码", "Go to page"), isPresented: $editing) {
                TextField("1–\(pages.last)", text: $number).keyboardType(.numberPad)
                Button(catalogWords(locale, "取消", "Cancel"), role: .cancel) {}
                Button(catalogWords(locale, "跳转", "Go")) {
                    if let value = Int(number) { page = value }
                }.disabled(!(1...pages.last).contains(Int(number) ?? 0))
            }
            Button { page = pages.current + 1 } label: {
                Image(systemName: "chevron.right").frame(width: 44, height: 44)
            }
            .accessibilityLabel(catalogWords(locale, "下一页", "Next page"))
            .disabled(pages.current == pages.last)
        }
        .buttonStyle(.borderless)
        .font(.subheadline)
        .tint(Color.tone(.accent))
        .frame(maxWidth: .infinity)
        .accessibilityIdentifier("catalog.pager")
    }
}
