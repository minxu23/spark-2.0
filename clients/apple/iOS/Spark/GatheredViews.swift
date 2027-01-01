import SparkCore
import SparkMobile
import SwiftUI

/// The pages 「会议」 and 「播客」: one card, and below it the meetings or the programmes instead of every text by itself.
struct GatheredListing: View {
    let connection: Connection
    let list: ShelfList
    let category: String
    /// The article stands beside the list, so choosing one selects it there.
    let marks: Bool
    @Binding var selection: ShelfItem.Key?
    let serviceArticles: () -> Void
    @State private var localModel = GatheredModel()
    @Environment(Place.self) private var place
    @State private var shown = Gathered.page
    @AppStorage("shelf.meetings.order") private var byUpdate = false
    @AppStorage("shelf.podcasts.order") private var byTime = false
    @State private var work = RowWork()

    private var isMeetings: Bool { category == "会议" }
    private var catalog: ShelfList? { connection.isLocal ? nil : connection.mediaList(isMeetings ? .meeting : .podcast) }
    private var model: GatheredModel { catalog.map { GatheredModel(catalog: $0) } ?? localModel }

    private var groups: [Gathering] {
        guard isMeetings, byUpdate else { return model.groups ?? [] }
        return (model.groups ?? []).sorted { ($0.name.isEmpty ? 1 : 0, -$0.updated, $0.name) < ($1.name.isEmpty ? 1 : 0, -$1.updated, $1.name) }
    }

    @State private var archive = false
    @State private var directory = false

    var body: some View {
        Group {
            if !archive, let groups = model.groups, !groups.isEmpty {
                MediaShelf(kind: isMeetings ? .meeting : .podcast, connection: connection, list: catalog ?? list, groups: groups,
                           recent: model.recent, generation: model.generation, work: work, selection: selection, open: open, archive: {
                    if connection.isLocal { archive = true } else { serviceArticles() }
                }, directory: $directory)
            } else {
                MediaPageLayout(fullPage: true) { _, _ in archiveList } aside: { _ in EmptyView() }
            }
        }
        .refreshable {
            if let catalog { return await catalog.loadMedia(refresh: true) }
            await connection.refreshGuests()
            await list.reload()
            await localModel.load(category, of: connection)
        }
        .modifier(RowQuestions(connection: connection, work: work, items: []))
        .gathers(localModel, category, of: connection, rows: list.items.count)
        .task(id: catalog.map(ObjectIdentifier.init)) {
            await catalog?.loadMedia()
        }
        .onChange(of: catalog?.items) { previous, current in
            guard let previous else { return }
            let allowed = Set((current ?? []).map(\.key))
            func wasRemoved(_ key: ShelfItem.Key) -> Bool {
                !allowed.contains(key) && previous.contains { $0.key == key }
            }
            if let article = place.steps.article, wasRemoved(article) { place.steps.article = nil }
            if let picked = selection, wasRemoved(picked) { selection = nil }
        }
        .navigationDestination(item: Bindable(place).steps.meeting) { name in
            detail(name) { MeetingPage(connection: connection, model: model, name: name, marks: false, selection: $selection) }
        }
        .navigationDestination(item: Bindable(place).steps.show) { name in
            detail(name) { ShowPage(connection: connection, model: model, name: name, marks: false, selection: $selection) }
        }
        .opensTalks(at: .list, connection: connection, model: model)
    }

    @ViewBuilder private func detail(_ name: String, @ViewBuilder page: @escaping () -> some View) -> some View {
        if UIDevice.current.userInterfaceIdiom == .pad {
            MediaPageLayout { _, _ in
                page().id(name)
            } aside: { narrow in
                MediaSidebar(kind: isMeetings ? .meeting : .podcast, groups: groups, recent: model.recent,
                             generation: model.generation, lead: model.group(name)?.talks.first?.id,
                             current: name, narrow: narrow) {
                    archive = false
                    directory = true
                    if isMeetings { place.steps.meeting = nil } else { place.steps.show = nil }
                } open: { talk in
                    place.open(talk, at: .page, of: connection, beside: marks ? $selection : nil)
                }
            }
        } else { page() }
    }

    private var archiveList: some View {
        List {
            if archive {
                Button("返回最近更新", systemImage: "chevron.left") { archive = false }
                    .frame(minHeight: UIDevice.current.userInterfaceIdiom == .pad ? 44 : nil).plainRow()
            }
            if let catalog, let problem = catalog.problem {
                Note(text: problem, action: ("重试", { Task { await catalog.loadMedia(refresh: true) } })).plainRow()
            } else if let catalog, !catalog.loaded {
                ProgressView("正在读取…").plainRow()
            } else if model.groups == nil, model.failed {
                Note(text: "这里的资料读不出来。", action: ("重试", { model.reload(category, of: connection) })).plainRow()
            } else if let groups = model.groups {
                if groups.isEmpty { Note(text: "这里还没有资料。").plainRow() } else if isMeetings { meetings } else { podcasts }
            }
        }
        .pageList()
        .overlay { if connection.isLocal, model.groups == nil, !model.failed { ProgressView("正在读取…") } }
    }

    private func open(_ talk: Talk) { place.open(talk, at: .list, of: connection, beside: marks ? $selection : nil) }

    // MARK: Meetings

    @ViewBuilder private var meetings: some View {
        if let first = groups.first {
            Button { place.selectGathering(category, first.name) } label: { MeetingCard(gathering: first) }
                .buttonStyle(.plain).cardRow()
            figures("\(groups.count)场，\(groups.reduce(0) { $0 + $1.talks.count })个议题",
                    choice: $byUpdate, off: "按会议时间", on: "最近更新")
            ForEach(groups.dropFirst()) { group in
                Button { place.selectGathering(category, group.name) } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(simplified: group.title).lettered(.title).foregroundStyle(Color.tone(.ink)).lineLimit(2)
                        Text([group.held(), "\(group.talks.count)个议题"].filter { !$0.isEmpty }.joined(separator: "，")).lettered(.meta).foregroundStyle(Color.tone(.muted))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
                }
                .buttonStyle(.plain).linedRow(isLast: group.id == groups.last?.id)
            }
        }
    }

    // MARK: Podcasts

    /// The newest episode of all, and its programme.
    private var newest: (show: Gathering, talk: Talk)? {
        groups.compactMap { group in group.latest.map { (group, $0) } }.max { $0.1.moment < $1.1.moment }
    }

    private var count: Int { groups.reduce(0) { $0 + $1.talks.count + $1.shorts.count } }

    @ViewBuilder private var podcasts: some View {
        let first = newest
        if let first {
            ShowCard(show: first.show, talk: first.talk) { place.selectGathering(category, first.show.name) } read: { open(first.talk) }.cardRow()
        }
        figures("\(groups.count)个节目，\(count)期", choice: $byTime, off: "按节目", on: "按时间")
        if byTime { times(without: first?.talk.id) } else {
            let others = groups.filter { $0.name != first?.show.name }
            ForEach(others) { group in
                Button { place.selectGathering(category, group.name) } label: {
                    let latest = group.latest ?? group.shorts.first
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(simplified: group.title).lettered(.title).foregroundStyle(Color.tone(.ink)).lineLimit(1)
                            Spacer(minLength: 8)
                            Text("\(group.talks.count + group.shorts.count)期").lettered(.meta).foregroundStyle(Color.tone(.muted)).layoutPriority(1)
                        }
                        if let latest {
                            Text(simplified: latest.title).lettered(.summary).foregroundStyle(Color.tone(.ink)).lineLimit(2)
                            Text([Gatherings.day(latest.moment), Gatherings.length(latest.seconds)].filter { !$0.isEmpty }.joined(separator: "，"))
                                .lettered(.meta).foregroundStyle(Color.tone(.muted))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
                }
                .buttonStyle(.plain).linedRow(isLast: group.id == others.last?.id)
            }
        }
    }

    /// Every episode by itself, under its month.
    @ViewBuilder private func times(without card: ShelfItem.Key?) -> some View {
        let all = MediaIndex.recent(groups, kind: .podcast, includingBriefs: true).filter { $0.id != card }
        let names = Dictionary(all.prefix(shown).map { ($0.id, $0.source) }) { first, _ in first }
        ForEach(Gathered.months(all.prefix(shown).map(\.talk)), id: \.title) { month in
            Gathered.heading(month.title)
            ForEach(month.talks) { talk in
                TalkRow(connection: connection, talk: talk, work: work, extra: [names[talk.id] ?? "", talk.isShort ? "简讯" : "", Gatherings.day(talk.moment)], isLast: talk.id == month.talks.last?.id,
                        chosen: marks && selection == talk.id) { open(talk) }
            }
        }
        if all.count > shown { MoreRow(left: all.count - shown, unit: "期") { shown += Gathered.page } }
    }

    /// How much there is, and how it is sorted, between the card and the list.
    private func figures(_ words: String, choice: Binding<Bool>, off: String, on: String) -> some View {
        HStack(spacing: 14) {
            Text(words)
            Spacer(minLength: 0)
            Menu {
                Picker("排序", selection: choice) { Text(off).tag(false); Text(on).tag(true) }.pickerStyle(.inline)
            } label: {
                HStack(spacing: 4) { Text(choice.wrappedValue ? on : off); Image(systemName: "chevron.down").imageScale(.small).accessibilityHidden(true) }
                    .fontWeight(.semibold).foregroundStyle(Color.tone(.accent)).frame(minHeight: 44).contentShape(.rect)
            }
            .accessibilityLabel("排序：\(choice.wrappedValue ? on : off)")
        }
        .lettered(.status).foregroundStyle(Color.tone(.muted))
        .plainRow().listRowInsets(EdgeInsets(top: 0, leading: 21, bottom: 0, trailing: 21))
    }
}

/// What both pages and the pages behind them read from. One for all, so that what was read shows on each.
@MainActor @Observable final class GatheredModel {
    private let catalog: ShelfList?
    private var localGroups: [Gathering]?
    private var localRecent = [MediaIndex.Entry]()
    private var localGeneration = 0
    var groups: [Gathering]? { catalog?.media?.groups ?? localGroups }
    var recent: [MediaIndex.Entry] { catalog?.media?.recent ?? localRecent }
    var generation: Int { catalog?.media?.generation ?? localGeneration }
    private(set) var failed = false

    init(catalog: ShelfList? = nil) { self.catalog = catalog }

    private func update(_ new: [Gathering], category: String) {
        localGroups = new
        localGeneration &+= 1
        localRecent = MediaIndex.recent(new, kind: category == "会议" ? .meeting : .podcast)
        failed = false
    }

    @ObservationIgnored private var reading: Task<Void, Never>?

    func load(_ category: String, of connection: Connection) async {
        do {
            guard let new = try await connection.gathered(category), !Task.isCancelled else { return }
            update(new, category: category)
        } catch {
            // What was read before stays.
            failed = true
        }
    }

    /// Read in a task of its own: the one of a column is cancelled as the column slides in, and does not start again.
    func reload(_ category: String, of connection: Connection) {
        reading?.cancel()
        reading = Task {
            // Every letter of a note counts as a change.
            if groups != nil, (try? await Task.sleep(for: .milliseconds(400))) == nil { return }
            await load(category, of: connection)
        }
    }

    func group(_ name: String) -> Gathering? { groups?.first { $0.name == name } }

    func item(_ key: ShelfItem.Key) -> ShelfItem? {
        for group in groups ?? [] {
            if let talk = group.all.first(where: { $0.id == key }) { return talk.item }
        }
        return nil
    }
}

/// How far into the meetings and programmes someone has gone. Kept with the window, not with a view,
/// which is made anew when an iPad is turned.
struct GatheredSteps: Equatable {
    var meeting: String?
    var track: String?
    var show: String?
    /// The article that a page of its own shows, where there is no room beside the list, and the page that opened it.
    var article: ShelfItem.Key?
    var from = Level.list

    enum Level { case list, page, track }

    /// The page that is on top.
    var deepest: Level { track != nil ? .track : meeting != nil || show != nil ? .page : .list }
}

extension Place {
    fileprivate func open(_ talk: Talk, at level: GatheredSteps.Level, of connection: Connection, beside selection: Binding<ShelfItem.Key?>?) { open(talk.item, at: level, of: connection, beside: selection) }

    func open(_ item: ShelfItem, at level: GatheredSteps.Level, of connection: Connection, beside selection: Binding<ShelfItem.Key?>?) {
        // No list of articles may have come to it, so its page is made here.
        _ = connection.page(connection.merged(item))
        if let selection { selection.wrappedValue = item.key } else { (steps.from, steps.article) = (level, item.key) }
    }
}

private struct OpensTalks: ViewModifier {
    let level: GatheredSteps.Level
    let connection: Connection
    let model: GatheredModel
    @Environment(Place.self) private var place

    private var opened: Binding<ShelfItem.Key?> {
        Binding { place.steps.from == level ? place.steps.article : nil } set: { if place.steps.from == level { place.steps.article = $0 } }
    }

    func body(content: Content) -> some View {
        content.navigationDestination(item: opened) { key in
            if let page = connection.page(key) ?? model.item(key).map({ connection.page(connection.merged($0)) }) {
                // The tabs make room for the article, as for one that was chosen in a list.
                ReaderView(page: page).id(key)
            }
        }
    }
}

private struct Gathers: ViewModifier {
    let model: GatheredModel
    let category: String
    let connection: Connection
    let rows: Int

    private struct Counted: Equatable { let stamp, rows, revision: Int; let total: Int? }

    func body(content: Content) -> some View {
        content.onChange(of: Counted(stamp: connection.stamp, rows: rows, revision: connection.revision, total: connection.facets.value?.total), initial: true) {
            if connection.isLocal { model.reload(category, of: connection) }
        }
    }
}

extension View {
    func gathers(_ model: GatheredModel, _ category: String, of connection: Connection, rows: Int) -> some View {
        modifier(Gathers(model: model, category: category, connection: connection, rows: rows))
    }

    func opensTalks(at level: GatheredSteps.Level, connection: Connection, model: GatheredModel) -> some View {
        modifier(OpensTalks(level: level, connection: connection, model: model))
    }

    fileprivate func cardRow() -> some View {
        selectionDisabled().listRowBackground(Color.tone(.paper)).listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 6, leading: 21, bottom: 4, trailing: 21))
    }

    /// A page behind one of the two, which names itself on its card.
    fileprivate func gatheredPage(_ title: String, tabletTitle: String? = nil) -> some View {
        navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    if let tabletTitle, UIDevice.current.userInterfaceIdiom == .pad {
                        Text(tabletTitle).font(.headline)
                    } else { Color.clear.frame(width: 1, height: 1).accessibilityHidden(true) }
                }
            }
            .subPage()
    }
}

private enum Gathered {
    /// A long list shows so many at first.
    static let page = 40

    /// By day, and on one day in the order of the list.
    static func byDay(_ talks: [Talk]) -> [Talk] {
        let calendar = Calendar.current
        let dated = talks.enumerated().map { place, talk in (day: calendar.startOfDay(for: Date(timeIntervalSince1970: Double(talk.moment))), place: place, talk: talk) }
        return dated.sorted { one, other in one.day == other.day ? one.place < other.place : one.day < other.day }.map(\.talk)
    }

    static func months(_ talks: [Talk]) -> [(title: String, talks: [Talk])] { runs(talks) { Gatherings.month($0.moment) } }

    static func runs(_ talks: [Talk], by name: (Talk) -> String) -> [(title: String, talks: [Talk])] {
        talks.reduce(into: []) { result, talk in
            let title = name(talk)
            if result.last?.title == title { result[result.count - 1].talks.append(talk) } else { result.append((title, [talk])) }
        }
    }

    @MainActor static func heading(_ title: String) -> some View {
        Text(title).font(.footnote.weight(.semibold)).foregroundStyle(Color.tone(.muted)).accessibilityAddTraits(.isHeader)
            .selectionDisabled().listRowBackground(Color.tone(.paper)).listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 20, leading: 21, bottom: 2, trailing: 21))
    }
}

/// One talk or episode: its number, its title, who presents it, and what is known of when and how long.
struct TalkRow: View {
    let connection: Connection
    let talk: Talk
    let work: RowWork
    var number: Int?
    var extra = [String]()
    var trailingDay: String?
    var isLast = false
    var chosen = false
    /// Set while the person chooses what to download.
    var choice: DownloadChoice?
    let open: () -> Void

    var body: some View {
        let item = connection.merged(talk.item), isRead = item.read == true, picks = choice?.picked != nil, isHere = !LibrarySync.canTake(talk.item)
        let facts = (extra + [Gatherings.length(talk.seconds), picks && isHere ? "已下载" : ""]).filter { !$0.isEmpty }.joined(separator: "，")
        Button { if picks { choice?.toggle([talk.item]) } else { open() } } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                if picks { PickMark(isOn: choice?.has([talk.item]) == true) }
                if let number { Text("\(number)").font(.subheadline).monospacedDigit().foregroundStyle(Color.tone(.muted)).frame(minWidth: 22, alignment: .leading) }
                VStack(alignment: .leading, spacing: 3) {
                    Text(simplified: talk.title).lettered(isRead ? .readTitle : .title).fontWeight(chosen ? .bold : isRead ? .regular : .semibold)
                        .foregroundStyle(Color.tone(isRead ? .muted : .ink)).lineLimit(3)
                    if !talk.by.isEmpty { Text(simplified: talk.by).lettered(.summary).foregroundStyle(Color.tone(.muted)).lineLimit(1) }
                    if !facts.isEmpty { Text(simplified: facts).lettered(.meta).foregroundStyle(Color.tone(.muted)) }
                }
                Spacer(minLength: 0)
                if let trailingDay {
                    Text(verbatim: trailingDay).font(.footnote).foregroundStyle(Color.tone(.muted)).fixedSize()
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain).disabled(picks && isHere).opacity(picks && isHere ? 0.55 : 1)
        .accessibilityValue(isRead ? "已读" : "未读").accessibilityAddTraits(picks && choice?.has([talk.item]) == true ? .isSelected : [])
        .modifier(ItemActions(connection: connection, item: item, work: work, choosesMany: false))
        .selectionDisabled().listRowBackground(RowBackground(selected: chosen, isLast: isLast)).listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 13, leading: 21, bottom: 14, trailing: 21))
    }
}

struct MoreRow: View {
    let left: Int
    let unit: String
    let more: () -> Void

    var body: some View {
        Button("再显示\(min(Gathered.page, left))\(unit)", action: more).buttonStyle(RoomyButton()).plainRow()
    }
}

/// Supporting material follows the agenda or episode list, with summaries grouped separately.
private struct GatheredExtras: View {
    let pages: [Talk]
    let kind: MediaIndex.Kind
    let historyTitle: String
    let open: (Talk) -> Void

    var body: some View {
        let nonOverviews = pages.filter { $0.role != .overview }
        ForEach(nonOverviews) { page in row(page, isLast: page.id == nonOverviews.last?.id) }
        let summaries = pages.filter { $0.role == .overview }
        if !summaries.isEmpty {
            DisclosureGroup {
                ForEach(summaries) { page in
                    let action = kind == .podcast ? "阅读节目总结" : page.track == nil ? "阅读大会总结" : "阅读分会总结"
                    row(page, action: action, isLast: page.id == summaries.last?.id)
                }
            } label: {
                Text(historyTitle).font(.subheadline).frame(minHeight: 44, alignment: .leading)
            }
            .selectionDisabled().plainRow()
        }
    }

    private func row(_ page: Talk, action: String? = nil, isLast: Bool) -> some View {
        Button { open(page) } label: {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    if let action { Text(action).font(.subheadline.weight(.semibold)).foregroundStyle(Color.tone(.accent)) }
                    Text(simplified: page.title).lettered(.summary).foregroundStyle(Color.tone(.ink))
                }
                Spacer(minLength: 8)
                Chevron()
            }
            .multilineTextAlignment(.leading)
            .frame(minHeight: 44).contentShape(.rect)
        }
        .buttonStyle(.plain).linedRow(top: 4, bottom: 4, isLast: isLast)
    }
}

// MARK: One meeting

struct MeetingPage: View {
    let connection: Connection
    let model: GatheredModel
    let name: String
    let marks: Bool
    @Binding var selection: ShelfItem.Key?
    @Environment(Place.self) private var place
    @State private var work = RowWork()
    @State private var words = ""
    @State private var byDate = false
    @State private var shown = Gathered.page
    @State private var choice = DownloadChoice()
    @Environment(MobileSession.self) private var session

    private func open(_ talk: Talk) { place.open(talk, at: .page, of: connection, beside: marks ? $selection : nil) }

    var body: some View {
        List {
            if let group = model.group(name) {
                HomeCard(gathering: group, kind: .meeting, words: group.meetingWords(), summary: "阅读大会总结", open: group.overview.map { overview in { open(overview) } }).cardRow()
                MediaSearchField(title: "搜索这场会议", words: $words)
                let query = words.trimmingCharacters(in: .whitespaces)
                let extras = (group.general + group.previousOverviews).filter { query.isEmpty || $0.title.localizedStandardContains(query) }
                if query.isEmpty { talks(group) } else { results(group, extraCount: choice.picked == nil ? extras.count : 0) }
                if choice.picked == nil {
                    GatheredExtras(pages: extras, kind: .meeting, historyTitle: "往期大会总结", open: open)
                }
            } else if model.groups != nil {
                Note(text: "这场会议已经不在资料库里。").plainRow()
            }
        }
        .pageList()
        .scrollDismissesKeyboard(.immediately)
        .navigationDestination(item: Bindable(place).steps.track) { TrackPage(connection: connection, model: model, meeting: name, track: $0, marks: marks, selection: $selection) }
        .modifier(RowQuestions(connection: connection, work: work, items: []))
        .modifier(Downloading(connection: connection, choice: choice, items: model.group(name)?.talks.map(\.item) ?? [], hint: model.group(name)?.tracks.isEmpty == false ? "可以选一个或几个分会" : "可以选一个或几个议题"))
        .opensTalks(at: .page, connection: connection, model: model)
        .gatheredPage(model.group(name)?.title ?? "会议", tabletTitle: "会议详情")
    }

    @ViewBuilder private func results(_ group: Gathering, extraCount: Int) -> some View {
        let found = group.found(words)
        Gathered.heading("\(found.count + extraCount)个结果")
        ForEach(found.prefix(100)) { talk in
            TalkRow(connection: connection, talk: talk, work: work, extra: [talk.track ?? ""], isLast: talk.id == found.prefix(100).last?.id, chosen: marks && selection == talk.id) { open(talk) }
        }
        if found.count > 100 { Text("只列前100个，多写几个字可以缩小范围。").font(.meta).foregroundStyle(Color.tone(.muted)).plainRow() }
    }

    @ViewBuilder private func talks(_ group: Gathering) -> some View {
        let tracks = group.tracks
        if tracks.isEmpty {
            choosing(group)
            numbered(group.talks)
        } else {
            if choice.picked == nil {
                Picker("查看方式", selection: $byDate) { Text("分会").tag(false); Text("按日期").tag(true) }
                    .pickerStyle(.segmented).plainRow().listRowInsets(EdgeInsets(top: 14, leading: 21, bottom: 6, trailing: 21))
            }
            if byDate { days(group) } else {
                choosing(group)
                ForEach(tracks, id: \.name) { one in
                    trackRow(one.name, one.talks.map(\.item), isLast: one.name == tracks.last?.name)
                    if UIDevice.current.userInterfaceIdiom == .pad, choice.picked == nil {
                        numbered(Array(one.talks.prefix(3)))
                    }
                }
                // Talks of no track still stand somewhere.
                let others = group.talks.filter { $0.track == nil }
                if !others.isEmpty { Gathered.heading("未分会"); numbered(others) }
            }
        }
    }

    /// The line above the tracks, which leads to choosing some of them.
    @ViewBuilder private func choosing(_ group: Gathering) -> some View {
        let items = group.talks.map(\.item), tracks = group.tracks
        if choice.picked != nil {
            let count = tracks.count { choice.has($0.talks.map(\.item)) } + group.talks.count { $0.track == nil && choice.has([$0.item]) }
            ChoiceHead(choice: choice, count: count, items: items).plainRow().listRowInsets(EdgeInsets(top: 10, leading: 21, bottom: 0, trailing: 21))
        } else if session.librarySync?.isPossible == true, items.contains(where: LibrarySync.canTake) {
            HStack {
                Text(tracks.isEmpty ? "\(items.count)个议题" : "\(tracks.count)个分会")
                Spacer(minLength: 0)
                Button("选择") { choice.picked = [] }.buttonStyle(RoomyButton()).fontWeight(.semibold)
            }
            .lettered(.status).foregroundStyle(Color.tone(.muted)).plainRow().listRowInsets(EdgeInsets(top: 10, leading: 21, bottom: 0, trailing: 21))
        }
    }

    private func trackRow(_ name: String, _ items: [ShelfItem], isLast: Bool) -> some View {
        let picks = choice.picked != nil, isHere = !items.contains(where: LibrarySync.canTake), moving = session.librarySync?.progress(of: items)
        return Button { if picks { choice.toggle(items) } else { place.steps.track = name } } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                if picks { PickMark(isOn: choice.has(items)) }
                Text(simplified: name).lettered(.title).foregroundStyle(Color.tone(.ink)).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Text(moving.map { "正在下载\($0.done) / \($0.all)" } ?? (picks && isHere ? "已下载" : "\(items.count)")).lettered(.meta).monospacedDigit().foregroundStyle(Color.tone(.muted))
                if !picks { Chevron() }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain).disabled(picks && isHere).opacity(picks && isHere ? 0.55 : 1)
        .accessibilityAddTraits(picks && choice.has(items) ? .isSelected : [])
        .linedRow(isLast: isLast)
    }

    /// In the order of the list of the meeting.
    @ViewBuilder private func numbered(_ talks: [Talk]) -> some View {
        let visible = Array(talks.prefix(shown))
        ForEach(Array(visible.enumerated()), id: \.element.id) { place, talk in
            TalkRow(connection: connection, talk: talk, work: work, number: place + 1, isLast: talk.id == visible.last?.id, chosen: marks && selection == talk.id, choice: choice) { open(talk) }
        }
        if talks.count > shown { MoreRow(left: talks.count - shown, unit: "个") { shown += Gathered.page } }
    }

    @ViewBuilder private func days(_ group: Gathering) -> some View {
        let all = Gathered.byDay(group.talks), years = Gatherings.year(group.first) != Gatherings.year(group.last)
        ForEach(Gathered.runs(Array(all.prefix(shown))) { (years ? "\(Gatherings.year($0.moment))年" : "") + Gatherings.day($0.moment) }, id: \.title) { day in
            Gathered.heading(day.title)
            ForEach(day.talks) { talk in
                TalkRow(connection: connection, talk: talk, work: work, extra: [talk.track ?? ""], isLast: talk.id == day.talks.last?.id, chosen: marks && selection == talk.id) { open(talk) }
            }
        }
        if all.count > shown { MoreRow(left: all.count - shown, unit: "个") { shown += Gathered.page } }
    }
}

private struct TrackPage: View {
    let connection: Connection
    let model: GatheredModel
    let meeting, track: String
    let marks: Bool
    @Binding var selection: ShelfItem.Key?
    @Environment(Place.self) private var place
    @State private var work = RowWork()

    private func open(_ talk: Talk) { place.open(talk, at: .track, of: connection, beside: marks ? $selection : nil) }

    var body: some View {
        let group = model.group(meeting), talks = group?.talks.filter { $0.track == track } ?? []
        List {
            VStack(alignment: .leading, spacing: 4) {
                Text(simplified: track).font(.title2.weight(.bold)).foregroundStyle(Color.tone(.ink)).accessibilityAddTraits(.isHeader)
                Text(simplified: "\(group?.title ?? "")，\(talks.count)个议题").lettered(.meta).foregroundStyle(Color.tone(.muted))
            }
            .padding(.top, UIDevice.current.userInterfaceIdiom == .pad ? 12 : 0)
            .plainRow()
            ForEach(Array(talks.enumerated()), id: \.element.id) { place, talk in
                TalkRow(connection: connection, talk: talk, work: work, number: place + 1, isLast: talk.id == talks.last?.id, chosen: marks && selection == talk.id) { open(talk) }
            }
            GatheredExtras(pages: group?.pages.filter { $0.track == track } ?? [], kind: .meeting, historyTitle: "分会总结", open: open)
        }
        .pageList()
        .centred(widest: UIDevice.current.userInterfaceIdiom == .pad ? BlueTopMeasure.widest : .infinity)
        .modifier(RowQuestions(connection: connection, work: work, items: []))
        .opensTalks(at: .track, connection: connection, model: model)
        .gatheredPage(track)
    }
}

// MARK: One programme

struct ShowPage: View {
    let connection: Connection
    let model: GatheredModel
    let name: String
    let marks: Bool
    @Binding var selection: ShelfItem.Key?
    @Environment(Place.self) private var place
    @State private var work = RowWork()
    @State private var part = Part.all
    @State private var words = ""
    @State private var shown = Gathered.page

    /// The kinds of what a programme holds. Only those that are there can be chosen.
    private enum Part: Hashable { case all, episodes, shorts, roundups }

    private func open(_ talk: Talk) { place.open(talk, at: .page, of: connection, beside: marks ? $selection : nil) }

    var body: some View {
        List {
            if let group = model.group(name) {
                HomeCard(gathering: group, kind: .podcast, words: group.showWords(), summary: "阅读节目总结", open: group.overview.map { overview in { open(overview) } }).cardRow()
                if UIDevice.current.userInterfaceIdiom == .pad {
                    MediaSearchField(title: "搜索节目内容", words: $words)
                }
                let parts: [(title: String, value: Part, talks: [Talk])] = [("播客", .episodes, group.talks), ("简讯", .shorts, group.shorts), ("综述", .roundups, group.roundups)]
                    .filter { !$0.talks.isEmpty }
                // What was chosen may be gone, such as after the last short was deleted.
                let chosen = parts.first { $0.value == part }
                if parts.count > 1 {
                    Chips(choices: [("全部", Part.all)] + parts.map { ($0.title, $0.value) }, chosen: [chosen?.value ?? .all]) { part = $0; shown = Gathered.page }.plainRow()
                }
                let selected = chosen?.talks ?? parts.flatMap(\.talks).sorted { ($0.moment, $1.item.id) > ($1.moment, $0.item.id) }
                let query = words.trimmingCharacters(in: .whitespacesAndNewlines)
                let talks = query.isEmpty ? selected : selected.filter { $0.title.localizedCaseInsensitiveContains(query) }
                let extras = group.pages.filter { query.isEmpty || $0.title.localizedStandardContains(query) }
                if !query.isEmpty && talks.isEmpty && extras.isEmpty { Text("没有匹配的内容").plainRow() }
                ForEach(Gathered.months(Array(talks.prefix(shown))), id: \.title) { month in
                    Gathered.heading(month.title)
                    ForEach(month.talks) { talk in
                        TalkRow(connection: connection, talk: talk, work: work, extra: [talk.role == .theme ? "主题综述" : talk.isShort ? "简讯" : "", Gatherings.day(talk.moment)], isLast: talk.id == month.talks.last?.id,
                                chosen: marks && selection == talk.id) { open(talk) }
                    }
                }
                if talks.count > shown { MoreRow(left: talks.count - shown, unit: "期") { shown += Gathered.page } }
                GatheredExtras(pages: extras, kind: .podcast, historyTitle: "往期节目总结", open: open)
            } else if model.groups != nil {
                Note(text: "这个节目已经不在资料库里。").plainRow()
            }
        }
        .pageList()
        .modifier(RowQuestions(connection: connection, work: work, items: []))
        .opensTalks(at: .page, connection: connection, model: model)
        .gatheredPage(model.group(name)?.title ?? "节目", tabletTitle: "播客详情")
    }
}
