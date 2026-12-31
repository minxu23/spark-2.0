import SparkCore
import SparkMobile
import SwiftUI

/// 「云端」: what the service has of the person. A meeting or a programme that came at once is one row, and any of it can be downloaded.
struct CloudListing: View {
    let connection: Connection
    /// The article stands beside the list, so choosing one selects it there.
    let marks: Bool
    @Binding var selection: ShelfItem.Key?
    @State private var shelf: CloudShelf?
    @State private var failed = false
    @State private var sort: CloudBatch.Sort?
    @State private var shown = 60
    @State private var choice = DownloadChoice()
    @State private var meetings = GatheredModel()
    @State private var shows = GatheredModel()
    @Environment(Place.self) private var place
    @Environment(MobileSession.self) private var session
    @Environment(\.isPhone) private var isPhone

    private static let part = ShelfFilter(list: .cloud)
    private var rows: (new: [CloudBatch], earlier: [CloudBatch]) { shelf?.rows(sort) ?? ([], []) }
    /// What is chosen stays so while another kind is shown.
    private var everything: [CloudBatch] { (shelf?.new ?? []) + (shelf?.earlier ?? []) }
    private var sync: LibrarySync? { session.librarySync }

    private struct Seen: Equatable { let stamp, revision, new, all: Int; let last: Date?, since: Int? }

    var body: some View {
        // The pages of a meeting and of a programme open within this column, as they do under 「会议」 and 「播客」.
        NavigationStack {
            list
                .navigationDestination(item: Bindable(place).steps.meeting) {
                    MeetingPage(connection: connection, model: meetings, name: $0, marks: false, selection: $selection).gathers(meetings, "会议", of: connection, rows: 0)
                }
                .navigationDestination(item: Bindable(place).steps.show) {
                    ShowPage(connection: connection, model: shows, name: $0, marks: false, selection: $selection).gathers(shows, "播客", of: connection, rows: 0)
                }
                .opensTalks(at: .list, connection: connection, model: meetings)
        }
    }

    private var list: some View {
        let (new, earlier) = rows, all = new + earlier
        return List {
            head(all).plainRow().listRowInsets(EdgeInsets(top: 2, leading: 21, bottom: 0, trailing: 21))
            if let problem = connection.guests?.problem {
                Note(text: problem, action: ("重试", { Task { await connection.refreshGuests() } })).plainRow()
            } else if failed, shelf == nil {
                Note(text: "这里的资料读不出来。", action: ("重试", { Task { await load() } })).plainRow()
            }
            if let shelf, !all.isEmpty || sort != nil {
                Chips(choices: [("全部", nil)] + CloudBatch.Sort.allCases.map { ("\($0.title) \(shelf.count($0).words)", $0) }, chosen: [sort]) { (sort, shown) = ($0, 60) }.plainRow()
            }
            if all.isEmpty, shelf != nil, connection.guests?.last != nil { Note(text: sort == nil ? "云端还没有文章。" : "这一类还没有内容。").plainRow() }
            if !new.isEmpty {
                TitledSection { ForEach(new) { row($0, isLast: $0.id == new.last?.id) } } header: { SectionTitle("上次登录以来") }
            }
            if !earlier.isEmpty {
                TitledSection {
                    ForEach(earlier.prefix(shown)) { row($0, isLast: $0.id == earlier.last?.id) }
                    if earlier.count > shown { Button("再往前看") { shown += 60 }.buttonStyle(RoomyButton()).plainRow() }
                } header: { if !new.isEmpty { SectionTitle("更早") } }
            }
        }
        .modifier(Downloading(connection: connection, choice: choice, items: everything.flatMap(\.items), hint: "可以选整场会议、整个节目或单篇"))
        .pageList()
        .overlay { if shelf == nil, !failed || connection.guests?.loading == true { ProgressView("正在读取…") } }
        .refreshable { await connection.refreshGuests() }
        .task(id: Seen(stamp: connection.stamp, revision: connection.revision, new: connection.guests?.tally.new ?? 0, all: connection.guests?.tally.all ?? 0,
                       last: connection.guests?.last, since: connection.guests?.since)) {
            // Every letter of a note counts as a change, and a download brings one after the other.
            if shelf != nil, (try? await Task.sleep(for: .milliseconds(400))) == nil { return }
            await load()
        }
        .navigationTitle(Self.part.title).navigationBarTitleDisplayMode(marks || isPhone ? .inline : .automatic)
        .toolbar {
            if isPhone, let pages = connection.siblings(of: Self.part) {
                ToolbarItem(placement: .principal) { Siblings(pages: pages.map { ($0.title, $0) }, current: Self.part) { place.base = $0 } }
            } else if isPhone || marks {
                SmallTitle(title: Self.part.title)
            }
            ToolbarItem(placement: .topBarTrailing) { Button("搜索云端", image: .search) { place.search(Self.part, isPhone: isPhone) }.tint(Color.tone(.ink)) }
        }
        .subPage()
    }

    private func load() async {
        do {
            guard let new = try await connection.cloud(), !Task.isCancelled else { return }
            (shelf, failed) = (new, false)
        } catch { failed = true }
    }

    @ViewBuilder private func head(_ all: [CloudBatch]) -> some View {
        if choice.picked != nil {
            ChoiceHead(choice: choice, count: everything.count { choice.has($0.items) }, items: all.flatMap(\.items))
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(simplified: status).monospacedDigit()
                Spacer(minLength: 0)
                if sync?.isPossible == true, all.contains(where: { $0.items.contains(where: LibrarySync.canTake) }) {
                    Button("选择") { choice.picked = [] }.buttonStyle(RoomyButton()).fontWeight(.semibold)
                }
            }
            .lettered(.status).foregroundStyle(Color.tone(.muted)).frame(minHeight: 44)
        }
    }

    private var status: String {
        guard let guests = connection.guests, guests.last != nil || guests.tally.all > 0 else { return "" }
        guard let since = guests.since else { return "共\(guests.tally.all.words)篇" }
        let day = Date(timeIntervalSince1970: Double(since))
        let before = "上次登录" + (Calendar.current.isDateInToday(day) ? "今天" : "") + CloudBatch.moment(since)
        return before + (guests.tally.new > 0 ? "，之后更新\(guests.tally.new.words)篇" : "，之后没有更新")
    }

    private func open(_ batch: CloudBatch) {
        switch batch.sort {
        case .meeting where !batch.isSingle: place.selectGathering("会议", batch.name)
        case .show where !batch.isSingle: place.selectGathering("播客", batch.name)
        default: place.open(batch.items[0], at: .list, of: connection, beside: marks ? $selection : nil)
        }
    }

    private func row(_ batch: CloudBatch, isLast: Bool) -> some View {
        let isHere = !batch.items.contains(where: LibrarySync.canTake), isPicking = choice.picked != nil
        let item = connection.merged(batch.items[0]), isRead = batch.isSingle && item.read == true
        let isChosen = marks && batch.isSingle && selection == batch.items[0].key
        let moving = sync?.progress(of: batch.items)
        return Button { if isPicking { choice.toggle(batch.items) } else { open(batch) } } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                if isPicking { PickMark(isOn: choice.has(batch.items)) }
                VStack(alignment: .leading, spacing: 0) {
                    Text(simplified: batch.isSingle ? item.title : batch.name).lettered(isRead ? .readTitle : .title).fontWeight(isChosen ? .bold : isRead ? .regular : .semibold)
                        .foregroundStyle(Color.tone(isRead ? .muted : .ink)).lineLimit(3)
                    let about = batch.isSingle ? item.summary ?? "" : batch.about
                    if !about.isEmpty { Text(simplified: about).lettered(.summary).foregroundStyle(Color.tone(.muted)).lineLimit(batch.isSingle ? 2 : 1).padding(.top, 3) }
                    RowFacts(batch.facts, moving.map { "正在下载\($0.done) / \($0.all)" } ?? (isHere ? "已下载" : CloudBatch.moment(batch.updated)), isAway: !isHere).padding(.top, 6)
                }
                .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain).disabled(isPicking && isHere).opacity(isPicking && isHere ? 0.55 : 1)
        .accessibilityElement(children: .combine).accessibilityAddTraits(isPicking && choice.has(batch.items) ? [.isButton, .isSelected] : .isButton)
        .selectionDisabled().listRowBackground(RowBackground(selected: isChosen, isLast: isLast)).listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 13, leading: 21, bottom: 14, trailing: 21))
    }
}

private extension CloudBatch.Sort {
    var title: String { switch self { case .meeting: "会议"; case .show: "播客"; case .article: "文章" } }
}

private extension CloudBatch {
    /// What it is and how much.
    var facts: String {
        guard isSingle else { return "\(sort.title)，" + (issues == 0 ? (isNew ? "总结有更新" : "只有总结") : "\(isNew ? "新增" : "")\(issues.words)\(sort == .meeting ? "个议题" : "期")") }
        return [items[0].categoryTitle, items[0].source ?? ""].filter { !$0.isEmpty }.joined(separator: "，")
    }

    static func moment(_ time: Int) -> String {
        let date = Date(timeIntervalSince1970: Double(time)), calendar = Calendar.current
        if calendar.isDateInToday(date) { return date.clockWords }
        if calendar.isDateInYesterday(date) { return "昨天" }
        return (calendar.isDate(date, equalTo: .now, toGranularity: .year) ? "" : "\(calendar.component(.year, from: date))年") + date.dayWords
    }
}

// MARK: Choosing what to download

/// What the person ticks before it is downloaded.
@Observable final class DownloadChoice {
    /// Nil while nothing is being chosen.
    var picked: Set<ShelfItem.Key>?
    /// Said for a moment after the end.
    var word: String?

    private func open(_ items: [ShelfItem]) -> [ShelfItem.Key] { items.filter(LibrarySync.canTake).map(\.key) }

    /// Whether all of these are chosen that are not here yet.
    func has(_ items: [ShelfItem]) -> Bool {
        let keys = open(items)
        return !keys.isEmpty && keys.allSatisfy { picked?.contains($0) == true }
    }

    func toggle(_ items: [ShelfItem]) { if has(items) { picked?.subtract(open(items)) } else { picked?.formUnion(open(items)) } }
}

struct PickMark: View {
    let isOn: Bool

    var body: some View {
        Image(systemName: isOn ? "checkmark.circle.fill" : "circle").imageScale(.large)
            .foregroundStyle(Color.tone(isOn ? .accent : .muted)).accessibilityHidden(true)
    }
}

/// Above the rows while some are being chosen.
struct ChoiceHead: View {
    let choice: DownloadChoice
    /// How many rows are chosen.
    let count: Int
    /// Everything that can be chosen here.
    let items: [ShelfItem]

    var body: some View {
        let isAll = choice.has(items)
        HStack(spacing: 16) {
            Text(count == 0 ? "选择要下载的内容" : "已选\(count)项").monospacedDigit().foregroundStyle(Color.tone(.ink))
            Spacer(minLength: 0)
            Button(isAll ? "取消全选" : "全选") { choice.toggle(items) }.buttonStyle(RoomyButton())
            Button("完成") { choice.picked = nil }.buttonStyle(RoomyButton()).fontWeight(.semibold)
        }
        .lettered(.status).frame(minHeight: 44)
    }
}

/// The bar at the end of a page: how much is chosen, and afterwards how far the download is.
struct Downloading: ViewModifier {
    let connection: Connection
    let choice: DownloadChoice
    /// Everything that can be chosen here.
    let items: [ShelfItem]
    let hint: String
    @Environment(Place.self) private var place
    @Environment(MobileSession.self) private var session
    @Environment(\.isPhone) private var isPhone

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .bottom, spacing: 0) { bar }
            .onChange(of: choice.picked != nil) { tell($1) }
            .onAppear { tell(choice.picked != nil) }
            .onDisappear { tell(false) }
            // Nothing of a service may stay on the screen without it.
            .onChange(of: session.connection?.id) { choice.picked = nil }
            .task(id: choice.word) {
                guard choice.word != nil, (try? await Task.sleep(for: .seconds(4))) != nil else { return }
                choice.word = nil
            }
    }

    private func tell(_ picks: Bool) { if picks { place.pickers.insert(ObjectIdentifier(choice)) } else { place.pickers.remove(ObjectIdentifier(choice)) } }

    @ViewBuilder private var bar: some View {
        if let sync = session.librarySync {
            if choice.picked != nil { choosing(sync) } else if let download = sync.download {
                if download.isOver {
                    line("已下载\(download.done.words)篇到本机", download.failed.isEmpty ? "" : "\(download.failed.count.words)篇没有取到，可以再选一次") {
                        Button("好") { sync.closeDownload() }.buttonStyle(RoomyButton())
                    }
                    .task { if download.failed.isEmpty, (try? await Task.sleep(for: .seconds(5))) != nil { sync.closeDownload() } }
                } else {
                    line("正在下载\(download.done.words) / \(download.all.words)篇", sync.downloadProblem ?? "") {
                        if sync.downloadProblem != nil { Button("重试") { sync.retryDownload() }.buttonStyle(RoomyButton()) }
                        Button("取消下载") {
                            sync.cancelDownload()
                            choice.word = "已取消，下载好的内容会保留"
                        }
                        .buttonStyle(RoomyButton())
                    }
                }
            } else if let word = choice.word { line(word, "") {} } else if let problem = sync.downloadProblem {
                line(problem, "") { Button("好") { sync.cancelDownload() }.buttonStyle(RoomyButton()) }
            }
        }
    }

    private func choosing(_ sync: LibrarySync) -> some View {
        let chosen = items.filter { choice.picked?.contains($0.key) == true && LibrarySync.canTake($0) }
        let unit = chosen.allSatisfy { $0.category == "会议" } ? "个议题" : chosen.allSatisfy { $0.category == "播客" } ? "期" : "篇"
        let sizes = chosen.compactMap(\.size)
        // An older service does not say how large they are.
        let size = sizes.count == chosen.count ? "约\(Int64(sizes.reduce(0, +)).formatted(.byteCount(style: .file)))，不含音频" : "不含音频"
        return line(chosen.isEmpty ? "尚未选择" : "\(chosen.count.words)\(unit)", chosen.isEmpty ? hint : size) {
            Button("下载到本机") {
                sync.take(chosen)
                choice.picked = nil
            }
            .font(.callout.weight(.semibold)).foregroundStyle(Color.tone(.paper))
            .padding(.horizontal, 18).frame(minHeight: 44).background(Color.tone(.accent), in: Capsule()).contentShape(.capsule)
            .buttonStyle(.plain).disabled(chosen.isEmpty).opacity(chosen.isEmpty ? 0.4 : 1)
        }
    }

    private func line(_ title: String, _ detail: String, @ViewBuilder buttons: () -> some View) -> some View {
        let words = VStack(alignment: .leading, spacing: 1) {
            Text(simplified: title).font(.callout.weight(.semibold)).monospacedDigit().foregroundStyle(Color.tone(.ink))
            if !detail.isEmpty { Text(simplified: detail).font(.meta).foregroundStyle(Color.tone(.muted)) }
        }
        .accessibilityElement(children: .combine)
        let buttons = HStack(spacing: 14) { buttons() }.font(.callout)
        // Large letters need two lines.
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) { words; Spacer(minLength: 0); buttons.fixedSize() }
            HStack(spacing: 14) { words.frame(maxWidth: .infinity, alignment: .leading); buttons.fixedSize() }
            VStack(alignment: .leading, spacing: 6) { words; buttons }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 21).padding(.vertical, 8).frame(minHeight: 60)
        .background(Color.tone(.bar).ignoresSafeArea(edges: isPhone && choice.picked != nil ? [.horizontal, .bottom] : .horizontal))
    }
}
