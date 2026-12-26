import SparkCore
import SparkMobile
import SwiftUI

/// The only search of a phone, wherever it is opened. It may begin with one part of the shelf and lead on to everything.
struct SearchView: View {
    let connection: Connection
    @State var scope: ShelfFilter
    @State private var typed = ""
    @State private var selection: ShelfItem.Key?
    @State private var chosen: String?
    @FocusState private var typing: Bool
    @AppStorage("search.recent") private var recent = ""
    @Environment(Place.self) private var place
    @Environment(\.accessibilityReduceMotion) private var still

    private struct Wish: Equatable {
        let words: String
        let scope: ShelfFilter
    }

    private var words: String { typed.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isWhole: Bool { scope == ShelfFilter() }

    var body: some View {
        let list = connection.search(scope, on: "search")
        NavigationStack {
            Group {
                if words.isEmpty {
                    SearchStart(connection: connection, isWhole: isWhole, recent: recent.split(separator: "\n").map(String.init), selection: $selection,
                                search: { typed = $0; typing = false }, clear: { recent = "" })
                } else {
                    ShelfListing(connection: connection, list: list, marks: false, selection: $selection, search: .init(widen: isWhole ? nil : { scope = ShelfFilter() }))
                        .id(scope)
                }
            }
            .scrollDismissesKeyboard(.immediately)
            .safeAreaInset(edge: .top, spacing: 0) { field }
            .toolbar(.hidden, for: .navigationBar)
            .background(Color.tone(.paper))
            .navigationDestination(item: $selection) { key in
                if let page = connection.page(key) { ReaderView(page: page) } else { Note(text: "这篇已经不在了。").padding(21) }
            }
        }
        .undoes(speaks: false)
        .task(id: Wish(words: words, scope: scope)) {
            guard !words.isEmpty, !list.answers(words) else { return }
            if list.loaded, (try? await Task.sleep(for: .milliseconds(300))) == nil { return }
            await list.reload(query: words)
        }
        .task {
            await connection.loadOpened()
        }
        .onAppear { if selection == nil { typing = true } }
        .onChange(of: selection) { if $1 != nil { keep() } }
    }

    private var field: some View {
        HStack(spacing: 14) {
            HStack(spacing: 10) {
                Image(.search).accessibilityHidden(true)
                TextField(isWhole ? "搜索" : "搜索\(scope.title)", text: $typed)
                    .focused($typing).submitLabel(.search).onSubmit(keep)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                    .foregroundStyle(Color.tone(.ink)).frame(minHeight: 44)
                if !typed.isEmpty {
                    Button("清空", systemImage: "xmark.circle.fill") { typed = ""; typing = true }.labelStyle(.iconOnly).buttonStyle(.plain).frame(minWidth: 44, minHeight: 44).contentShape(.rect)
                }
            }
            .foregroundStyle(Color.tone(.muted))
            .padding(.horizontal, 16).frame(minHeight: 46).background(Color.tone(.side), in: RoundedRectangle(cornerRadius: 23, style: .continuous))
            Button("取消") { place.finding = nil }.buttonStyle(RoomyButton()).fontWeight(.semibold)
        }
        .padding(.horizontal, 21).padding(.top, 4).padding(.bottom, 6)
        .background(Color.tone(.paper).ignoresSafeArea())
    }

    /// The last five that led somewhere. They stay on this phone.
    private func keep() {
        guard !words.isEmpty else { return }
        recent = ([words] + recent.split(separator: "\n").map(String.init).filter { $0 != words }).prefix(5).joined(separator: "\n")
    }
}

/// What stands there before the first word: what was opened and what was searched last.
private struct SearchStart: View {
    let connection: Connection
    let isWhole: Bool
    let recent: [String]
    @Binding var selection: ShelfItem.Key?
    let search: (String) -> Void
    let clear: () -> Void
    @Environment(Place.self) private var place

    var body: some View {
        List(selection: $selection) {
            if isWhole {
                let opened = connection.opened.prefix(3)
                TitledSection {
                    if opened.isEmpty, !connection.openings.loading { Text("暂无文章").lettered(.summary).foregroundStyle(Color.tone(.muted)).plainRow() }
                    ForEach(opened, id: \.key) { one in
                        PlainRow(one.title, connection.facts(of: one)).accessibilityAddTraits(.isButton).itemRow(one.key, selected: false, isLast: one.key == opened.last?.key)
                    }
                } header: {
                    SectionTitle("最近打开", action: connection.opened.count > 3 ? ("全部", { place.open(ShelfFilter(list: .recent)) }) : nil)
                }
                if !recent.isEmpty {
                    TitledSection {
                        ForEach(recent, id: \.self) { words in
                            Button { search(words) } label: { PlainRow(words) }.buttonStyle(.plain).linedRow(isLast: words == recent.last)
                        }
                    } header: { SectionTitle("最近搜索", action: ("清除", clear)) }
                }
            }
        }
        .pageList()
    }
}

extension Connection {
    /// How far it was read and what was marked in it.
    func facts(of one: Opened) -> String {
        guard let item = one.item.map(merged) else { return (one.device.map { "在「\($0)」上，" } ?? "") + one.at.formatted(.relative(presentation: .named)) }
        let marks = marks(of: item)
        return [item.read == true ? "已读完" : progress(of: item).map { "已读 \(Int(($0 * 100).rounded()))%" }, marks > 0 ? "\(marks) 处划线" : nil,
                one.device.map { "在「\($0)」上打开" }].compactMap { $0 }.joined(separator: "，")
    }
}
