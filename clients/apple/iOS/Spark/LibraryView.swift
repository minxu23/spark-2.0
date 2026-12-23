import SparkCore
import SparkMobile
import SwiftUI

/// A list with its reading page. One column on a phone, two where there is room.
struct LibraryView: View {
    let connection: Connection
    let list: ShelfList
    @Binding var selection: ShelfItem.Key?
    @Environment(Place.self) private var place
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.scenePhase) private var phase

    var body: some View {
        NavigationSplitView {
            listing
                .paperBehindTabs()
                .navigationSplitViewColumnWidth(min: 280, ideal: 340, max: 420)
        } detail: {
            if let selection, let page = connection.page(selection) {
                ReaderView(page: page)
                    .id(selection)
                    .toolbar(width == .compact ? .hidden : .automatic, for: .tabBar)
            } else {
                ContentUnavailableView("选一篇开始读", image: "TabShelf")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(.paper))
            }
        }
        .navigationSplitViewStyle(.balanced)
        .task { if !list.loaded { await list.reload() } }
        .onChange(of: phase) {
            if phase == .active { Task { await list.refreshAfterMidnight() } }
        }
    }

    @ViewBuilder private var listing: some View {
        if list.onlyToday {
            rows
                .navigationTitle("今天")
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("搜索", image: .search) {
                            place.tab = .shelf
                            place.searching = true
                        }
                    }
                }
        } else {
            @Bindable var place = place
            rows
                .navigationTitle("书架")
                .searchable(text: $place.search, isPresented: $place.searching,
                            placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索标题和正文")
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .task(id: place.search) {
                    let words = place.search.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard list.loaded || !words.isEmpty, words != list.query || list.problem != nil else { return }
                    guard (try? await Task.sleep(for: .milliseconds(300))) != nil else { return }
                    await list.reload(query: words)
                }
        }
    }

    private var rows: some View {
        List(selection: $selection) {
            Section {
                if let problem = list.problem {
                    Note(text: problem, action: ("重试", { Task { await retry() } })).plainRow()
                }
                if list.loaded, list.items.isEmpty, !list.loading { empty.plainRow() }
                ForEach(list.items, id: \.key) { item in
                    ItemRow(item: item, today: list.onlyToday, selected: chosen(item))
                        .tag(item.key)
                        .listRowBackground(RowBackground(selected: chosen(item)))
                        .listRowSeparatorTint(Color(.rule))
                        .listRowInsets(EdgeInsets(top: 12, leading: 21, bottom: 12, trailing: 21))
                }
                if list.hasMore, list.problem == nil {
                    HStack { Spacer(); ProgressView(); Spacer() }
                        .plainRow()
                        .id(list.items.count)
                        .onAppear { Task { await list.loadMore() } }
                }
            } header: {
                header
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        // The keyboard has round corners, so the page colour reaches behind it.
        .background(Color(.paper).ignoresSafeArea())
        .overlay { if list.loading, !list.loaded { ProgressView("正在读取…") } }
        .refreshable { await list.reload() }
    }

    /// In one column the article covers the list, so no row stays marked.
    private func chosen(_ item: ShelfItem) -> Bool { selection == item.key && width != .compact }

    private var header: some View {
        HStack {
            Text(connection.service.title)
            Spacer()
            if list.onlyToday {
                Text(Date(), format: .dateTime.month().day().weekday(.wide))
            } else if !list.query.isEmpty {
                Text("「\(list.query)」的结果").lineLimit(1)
            }
        }
        .font(.meta)
        .foregroundStyle(Color(.muted))
        .textCase(nil)
        .listRowInsets(EdgeInsets(top: 6, leading: 21, bottom: 6, trailing: 21))
    }

    @ViewBuilder private var empty: some View {
        if list.onlyToday {
            Note(text: "今天还没有更新的资料。", action: ("看全部资料", { place.tab = .shelf }))
        } else if list.query.isEmpty {
            Note(text: "这个空间里还没有资料。在电脑上收录或整理后，会显示在这里。")
        } else {
            Note(text: "没有找到「\(list.query)」。搜索范围是你在 \(connection.service.title) 上有权限阅读的标题和正文。")
        }
    }

    private func retry() async {
        if list.loaded, list.hasMore, list.onlyToday || place.search == list.query {
            await list.loadMore()
        } else {
            await list.reload(query: list.onlyToday ? nil : place.search.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }
}

private extension View {
    /// On iPad the tabs sit above both columns, where the system would show its own white or black.
    @ViewBuilder func paperBehindTabs() -> some View {
        if #available(iOS 18, *) {
            containerBackground(Color(.paper), for: .navigationSplitView)
        } else {
            self
        }
    }

    func plainRow() -> some View {
        listRowBackground(Color(.paper)).listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 8, leading: 21, bottom: 8, trailing: 21))
    }
}

private struct RowBackground: View {
    let selected: Bool

    var body: some View {
        if selected {
            RoundedRectangle(cornerRadius: 4).fill(Color(.soft))
                .overlay(alignment: .leading) { Color(.signal).frame(width: 3).padding(.vertical, 12) }
                .padding(.horizontal, 9)
                .background(Color(.paper))
        } else {
            Color(.paper)
        }
    }
}

private struct ItemRow: View {
    let item: ShelfItem
    let today, selected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(verbatim: item.title).font(.rowTitle).fontWeight(selected ? .bold : nil).foregroundStyle(Color(.ink))
            HStack(spacing: 6) {
                Text(item.kind == .job ? "节目" : "文章")
                Text("·").accessibilityHidden(true)
                Text(Date(timeIntervalSince1970: Double(item.updated)),
                     format: today ? .dateTime.hour().minute() : .dateTime.year().month().day())
            }
            .font(.meta).foregroundStyle(Color(.muted))
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}
