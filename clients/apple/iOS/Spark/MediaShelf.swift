import SparkCore
import SparkMobile
import SwiftUI

/// Match the bookcase's centred reading column and its optional trailing column.
/// A full-width directory spans both columns, keeping the same outside edges.
struct MediaPageLayout<Content: View, Aside: View>: View {
    var fullPage = false
    @ViewBuilder let content: (_ showsAside: Bool, _ compactLead: Bool) -> Content
    @ViewBuilder let aside: (_ narrow: Bool) -> Aside
    @Environment(Place.self) private var place
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        GeometryReader { space in
            let width = space.size.width
            let tablet = UIDevice.current.userInterfaceIdiom == .pad
            let review = tablet && place.mediaReview && place.showsColumn
            let wide = width >= 700 && !typeSize.isAccessibilitySize
            let shared = tablet && place.showsColumn && !review
            let column = shared ? SideColumn.width(in: width) + 1 : min(328, width * 0.30)
            let extra = tablet ? max(0, width - (shared ? column : 0) - BlueTopMeasure.widest) / 2 : 0
            let shows = wide && !place.columnHidden && !review && !fullPage
            let trailing = shared && !shows ? 0 : extra
            let rail = tablet && !shared ? min(column, 230) : column
            let inset = shared ? BlueTopMeasure.margin + 1 : 9
            HStack(alignment: .top, spacing: 0) {
                content(shows, width - extra - trailing - (shows ? rail : 0) < 560)
                    .padding(.trailing, shared ? trailing : 0)
                if shows {
                    ScrollView {
                        aside(rail - inset - BlueTopMeasure.margin < 230)
                            .padding(.leading, inset).padding(.trailing, BlueTopMeasure.margin).padding(.top, 8)
                    }
                    .frame(width: rail)
                }
            }
            .padding(.leading, extra).padding(.trailing, shared ? 0 : trailing)
        }
        .background(Color.tone(.paper))
    }
}

/// Keep the main shelf's navigation path, menus and download actions on the new home page.
struct MediaShelf: View {
    let kind: MediaIndex.Kind
    let connection: Connection
    let list: ShelfList
    let groups: [Gathering]
    let recent: [MediaIndex.Entry]
    let generation: Int
    let work: RowWork
    let selection: ShelfItem.Key?
    let open: (Talk) -> Void
    let archive: () -> Void

    @Environment(Place.self) private var place
    @Environment(\.dynamicTypeSize) private var typeSize
    @Binding var directory: Bool
    @State private var query = ""
    @State private var shown = 40
    @State private var revision = 0

    private var tablet: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    private var title: String { kind == .meeting ? "我的会议" : tablet ? "我的播客" : "我的节目" }

    var body: some View {
        let _ = revision
        let card = MediaIndex.shelfLead(recent: recent, groups: groups, kind: kind, record: connection.store.record)
        MediaPageLayout(fullPage: directory) { showsAside, compactLead in
            if directory { allSources }
            else { feed(wide: showsAside, compactLead: tablet ? compactLead : !showsAside, card: card) }
        } aside: { narrow in
            if tablet { sidebar(card?.lead, compact: false, narrow: narrow) }
            else { covers(wide: true) }
        }
        // Reading positions change without re-rendering the entire shelf on each scroll.
        .onChange(of: selection) { if selection == nil { revision += 1 } }
        .onChange(of: place.steps.article) { if place.steps.article == nil { revision += 1 } }
    }

    private func sidebar(_ lead: MediaIndex.Lead?, compact: Bool, narrow: Bool = false) -> some View {
        MediaSidebar(kind: kind, groups: groups, recent: recent, generation: generation, lead: lead?.item.key,
                     compact: compact, narrow: narrow,
                     directory: { query = ""; directory = true }, open: open)
    }

    private func feed(wide: Bool, compactLead: Bool, card: (lead: MediaIndex.Lead, entry: MediaIndex.Entry)?) -> some View {
        return List {
            if let card {
                Button { open(card.entry.talk) } label: {
                    MediaLead(lead: card.lead, source: .init(name: card.entry.source, kind: kind), kind: kind, compact: compactLead, tablet: tablet)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("media.lead")
                .padding(.top, tablet ? 15 : 0)
                .plainRow()
            }
            if !wide {
                if tablet { sidebar(card?.lead, compact: true).plainRow() }
                else { covers(wide: false).plainRow() }
            }
            HStack {
                Text("最近更新").font(.headline).foregroundStyle(Color.tone(.ink))
                Spacer()
                Button(kind == .meeting ? (connection.isLocal ? "全部会议" : "全部资料") : "全部单集", action: archive)
                    .buttonStyle(.plain).foregroundStyle(Color.tone(.accent)).font(.subheadline).frame(minHeight: 44)
            }.plainRow()
            ForEach(recent.prefix(shown)) { row in
                let day = Gatherings.day(kind == .meeting ? row.talk.updated : row.talk.moment)
                TalkRow(connection: connection, talk: row.talk, work: work,
                        extra: tablet && wide ? [row.source, row.talk.track ?? ""] : [row.source, day],
                        trailingDay: tablet && wide ? day : nil,
                        isLast: row.id == recent.last?.id, chosen: selection == row.id) { open(row.talk) }
                    .accessibilityIdentifier("media.article")
            }
            if !connection.isLocal {
                if let problem = list.problem {
                    Note(text: problem, action: ("重试", { Task { await list.reload() } })).plainRow()
                } else if list.hasMore && shown >= recent.count {
                    Button("加载更多") { Task { await list.loadMore() } }.plainRow()
                }
            }
            if recent.count > shown {
                MoreRow(left: recent.count - shown, unit: kind == .meeting ? "篇" : "期") { shown += 40 }
            }
        }
        .pageList()
    }

    private func covers(wide: Bool) -> some View {
        VStack(spacing: 10) {
            HStack {
                Text(title).font(.headline).foregroundStyle(Color.tone(.ink))
                Spacer()
                Button("全部 ›") { query = ""; directory = true }
                    .accessibilityIdentifier("media.directory")
                    .buttonStyle(.plain).font(.subheadline).foregroundStyle(Color.tone(.accent)).frame(minHeight: 44)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: wide ? 15 : 10, alignment: .top),
                                     count: wide || typeSize.isAccessibilitySize ? 2 : 4), spacing: 18) {
                ForEach(groups.prefix(wide ? 6 : 4)) { tile($0, caption: wide) }
            }
        }
    }

    private func tile(_ group: Gathering, caption: Bool) -> some View {
        let source = MediaIndex.Source(name: group.title, kind: kind)
        let tally = kind == .meeting ? "\(group.talks.count)个议题" : "\(group.talks.count + group.shorts.count)期"
        return Button {
            if kind == .meeting { place.steps.meeting = group.name } else { place.steps.show = group.name }
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                MediaArtwork(source: source, kind: kind)
                if caption {
                    Text(simplified: group.title).lineLimit(2).font(.subheadline.weight(.semibold)).foregroundStyle(Color.tone(.ink))
                    Text(tally).font(.meta).foregroundStyle(Color.tone(.muted))
                }
            }.contentShape(.rect)
        }
        .buttonStyle(CoverPress())
        .accessibilityLabel(group.title + "，" + tally)
        .accessibilityIdentifier("media.cover." + group.title)
    }

    private var allSources: some View {
        let filtered = groups.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) }
        return ScrollView {
            HStack {
                Button("返回", systemImage: "chevron.left") { directory = false }.frame(minHeight: 44)
                Spacer()
                Text(title).font(.headline)
            }.padding(.top, tablet ? 8 : 0)
            TextField(kind == .meeting ? "会议名称或年份" : "节目名称", text: $query)
                .padding(.horizontal, 16).frame(minHeight: 44).background(Color.tone(.side), in: Capsule())
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 108, maximum: 156), spacing: 15, alignment: .top)], spacing: 22) {
                ForEach(filtered) { tile($0, caption: true) }
            }.padding(.top, 14)
            if !connection.isLocal && list.hasMore {
                Button("加载更多") { Task { await list.loadMore() } }.frame(minHeight: 44)
            } else if filtered.isEmpty {
                Text("没有匹配的内容").foregroundStyle(Color.tone(.muted))
            }
        }.contentMargins(.horizontal, BlueTopMeasure.margin, for: .scrollContent)
    }
}
