import SparkMobile
import SwiftUI

extension ShelfPage {
    func podcasts(_ items: [Article], _ all: [Article]) -> some View {
        let episodes = all.filter { !$0.isShowSummary && !$0.isRoundup }
        let shelf = PodcastShelf(episodes, pins: catalog.shows, now: .now) { ws.isRead($0) }
        let included = Set(items.map(\.id))
        let sorted = shelf.episodes.filter { included.contains($0.id) }
        let topics = topicsForShelf(all)
        let names = orderedUnique(sorted.map(\.showName))
        let inShow = !view.source.isEmpty
        let selected = shelf.groups[view.source]?.first
        let home = view.mode == "首页" && !view.filtered && ws.shelfQuery.isEmpty
        let lead = home ? catalog.podcastLead(sorted, library: ws.local, history: ws.recentlyRead, spots: ws.savedSpots) : nil
        let folders = Set((shelf.groups[view.source] ?? []).compactMap(\.showFolder))
        let extras = ws.shelfQuery.isEmpty ? ws.articles.filter {
            ws.visibleMedia($0) && $0.isRoundup && folders.contains($0.showFolder ?? "")
        }.sorted { ($0.modified ?? .distantPast) > ($1.modified ?? .distantPast) } :
            items.filter { $0.isRoundup || $0.isShowSummary }
        let feed = sorted.filter { $0.id != lead?.article.id }
        let list = view.oldestPodcastFirst ? Array(feed.reversed()) : feed
        return Group {
            if !inShow && view.mode == "节目" {
                scrolling {
                    HStack {
                        link("‹　返回单集") { change { $0.mode = "首页" } }
                        Text(verbatim: "\(names.count)档节目").font(.system(size: 12)).foregroundStyle(Theme.muted).tightDigits()
                        Spacer()
                        MediaShelfFilter(field: .topic, values: topics, selection: view.group) { topic in
                            change { $0.group = topic }
                        }
                        link(view.orderByName ? "按名称 ↑" : "最近更新 ↓") { change { $0.orderByName.toggle() } }
                        podcastOptions
                    }.padding(.bottom, 24)
                    let ordered = view.orderByName ? names.sorted { $0.localizedStandardCompare($1) == .orderedAscending } : names
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 137, maximum: 168), spacing: 22)], alignment: .leading, spacing: 28) {
                        ForEach(Array(ordered.prefix(view.limit)), id: \.self) { name in
                            if let entries = shelf.groups[name] {
                                showTile(name, episodes: entries, "\(entries.count)期").id(name)
                            }
                        }
                    }.frame(maxWidth: 960, alignment: .leading).scrollTargetLayout()
                    more(names.count, "档")
                }
            } else {
                columns {
                    if let selected {
                        podcastHeader(selected, episodes: shelf.groups[selected.showName] ?? [])
                    } else if inShow {
                        link("‹　返回") { catalog.back(ws) }
                    } else if let lead {
                        PodcastFeature(ws: ws, lead: lead, width: podcastFeedWidth)
                            // Align the card edge with the visible top of the 18 pt rail heading.
                            .padding(.top, width >= 770 ? 6.5 : 0)
                            .padding(.bottom, 26)
                    }
                    podcastFeedHeading(count: list.count, selected: inShow)
                    ForEach(Array(list.prefix(view.limit))) { item in
                        PodcastEpisodeRow(ws: ws, item: item, previewItems: list).id(item.id)
                    }
                    if inShow && list.isEmpty {
                        podcastShowEmpty
                    } else if !list.isEmpty || (lead == nil && extras.isEmpty) {
                        more(list.count, "期")
                    }
                    if !extras.isEmpty {
                        heading(ws.shelfQuery.isEmpty ? "主题综述" : "总结与综述", "\(extras.count)篇") { EmptyView() }.padding(.top, 26)
                        ForEach(extras) { item in PodcastEpisodeRow(ws: ws, item: item, previewItems: extras).id(item.id) }
                    }
                } rail: {
                    podcastRail(shelf, topics: topics)
                }
            }
        }
        .sheet(isPresented: $podcastFilters) { ShelfFilters(ws: ws) }
        .sheet(isPresented: $podcastBackfill) { PodcastChapterBackfill(workspace: ws) }
        .sheet(item: $showWriting) { request in
            if let jobs = ws.jobs { ShowSummarySheet(workspace: ws, jobs: jobs, folder: request.folder, roundup: request.roundup) }
        }
    }

    private var podcastShowEmpty: some View {
        VStack(spacing: 14) {
            Text("此节目没有匹配的单集").foregroundStyle(Theme.muted)
            link("显示本节目全部单集") {
                ws.shelfQuery = ""
                ws.place = "全部"
                ws.ownership = "全部"
                change {
                    $0.group = ""
                    $0.status = ""
                }
            }
        }.frame(maxWidth: .infinity).padding(.vertical, 50)
    }

    private var podcastFeedWidth: CGFloat {
        return width - insets - (width >= 770 ? gap + railWidth : 0)
    }

    private func podcastHeader(_ item: Article, episodes: [Article]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                link("‹　返回") { catalog.back(ws) }
                Spacer()
                let folders = Set(episodes.compactMap(\.showFolder))
                if let summary = ws.articles.filter({ ws.visibleMedia($0) && $0.isShowSummary && folders.contains($0.showFolder ?? "") })
                    .max(by: { ($0.modified ?? .distantPast) < ($1.modified ?? .distantPast) }) {
                    link("阅读节目总结") { ws.open(summary) }
                }
                link(catalog.shows.contains(item.showName) ? "取消固定" : "固定节目") { togglePin(item.showName) }
            }
            HStack(spacing: 20) {
                ShowArt(ws: ws, name: item.showName, episodes: episodes, permanent: true).frame(width: 82, height: 82)
                VStack(alignment: .leading, spacing: 6) {
                    Text(item.showName).font(.system(size: 24, weight: .bold))
                    Text(item.shelfSubject + "　·　共\(episodes.count)期").foregroundStyle(Theme.muted).tightDigits()
                }
            }
        }.padding(.bottom, 24)
    }

    private func podcastFeedHeading(count: Int, selected: Bool) -> some View {
        let isSearch = !ws.shelfQuery.isEmpty
        let filtered = !view.group.isEmpty || !["", "未读"].contains(view.status) || ws.place != "全部" || ws.ownership != "全部"
        let title = selected || view.mode == "单集" ? "\(count)期单集" :
            isSearch ? "搜索结果" : !view.group.isEmpty ? view.group : "最近更新"
        return HStack(spacing: 10) {
            if !selected && (filtered || isSearch || view.mode != "首页") {
                Button("返回最近更新", systemImage: "chevron.left") { ws.resetFilters() }
                    .labelStyle(.iconOnly).foregroundStyle(prefs.accent)
            }
            Text(title).font(.system(size: 18, weight: .bold)).lineLimit(1).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                ForEach(["", "未读"], id: \.self) { status in
                    let active = view.status == status
                    Button {
                        change { $0.status = status }
                    } label: {
                        Text(status.isEmpty ? "全部" : status)
                            .font(.system(size: 13, weight: active ? .semibold : .regular))
                            .foregroundStyle(active ? prefs.accent : Theme.muted)
                            .frame(width: 52, height: 26)
                            .background(active ? Theme.soft : .clear, in: .rect(cornerRadius: 6))
                            .contentShape(Rectangle())
                    }.accessibilityAddTraits(active ? .isSelected : [])
                }
            }.padding(3).background(Theme.sidebar, in: .rect(cornerRadius: 9))
            if ws.isLocal, ws.jobs != nil {
                Button("收录单集", systemImage: "plus") { ws.collectEpisode() }
                    .buttonStyle(.plain).font(.system(size: 13, weight: .medium)).foregroundStyle(prefs.accent)
                    .fixedSize().help("贴一期的链接收录下来，不订阅节目")
                    .accessibilityIdentifier("shelf.podcast.collect")
            }
            podcastOptions
        }.padding(.bottom, 4)
    }

    private var podcastOptions: some View {
        Menu {
            Button("筛选…") { podcastFilters = true }
            if view.mode != "节目" {
                Button(view.oldestPodcastFirst ? "最新在前" : "最早在前") { change { $0.oldestPodcastFirst.toggle() } }
                Button(view.hidePodcastSummary ? "显示摘要" : "隐藏摘要") { change { $0.hidePodcastSummary.toggle() } }
            }
            Divider()
            Button("全部单集") {
                ws.resetFilters()
                change { $0.mode = "单集" }
            }
            Button("节目目录") { showPodcastDirectory() }
            Button("管理固定节目…") { catalog.directory = true }
            if ws.isLocal, ws.jobs != nil {
                Divider()
                if !view.source.isEmpty, let folder = currentShowFolder {
                    Button("生成节目总结…") { showWriting = .init(folder: folder, roundup: false) }
                        .accessibilityIdentifier("shelf.show.summary")
                    Button("生成专题汇总…") { showWriting = .init(folder: folder, roundup: true) }
                        .accessibilityIdentifier("shelf.show.roundup")
                }
                Button("补齐章节短标题…") { podcastBackfill = true }
                    .accessibilityIdentifier("shelf.chapterBackfill")
            }
        } label: {
            Label("筛选与更多操作", systemImage: "slider.horizontal.3").labelStyle(.iconOnly)
                .frame(width: 28, height: 30).foregroundStyle(prefs.accent)
        }
        .fixedSize().menuStyle(.borderlessButton).menuIndicator(.hidden).help("筛选与更多操作")
    }

    /// Where the episodes of the programme on the page lie.
    private var currentShowFolder: String? {
        let folders = ws.articles.filter { $0.showName == view.source && !$0.isAbout }.compactMap(\.showFolder)
        return Dictionary(grouping: folders) { $0 }.max { ($0.value.count, $1.key) < ($1.value.count, $0.key) }?.key
    }

    private func showPodcastDirectory() {
        if !view.source.isEmpty { catalog.back(ws) }
        change { $0.mode = "节目" }
    }

    private func podcastRail(_ shelf: PodcastShelf, topics: [String]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("我的节目").font(.system(size: 18, weight: .bold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("全部\(shelf.groups.count)档") { showPodcastDirectory() }
                    .font(.system(size: 13, weight: .medium)).foregroundStyle(prefs.accent)
            }.frame(height: 30).padding(.bottom, 16)
            if !shelf.featured.isEmpty {
                HStack {
                    Text(shelf.pinned.isEmpty ? "近期更新" : "固定节目").fontWeight(.semibold)
                    Spacer()
                    Button("管理") { catalog.directory = true }
                        .foregroundStyle(prefs.accent)
                        .accessibilityLabel("管理固定节目")
                }.font(.system(size: 13)).padding(.bottom, 8)
            }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 16), GridItem(.flexible())], alignment: .leading, spacing: 18) {
                ForEach(shelf.featured, id: \.self) { name in
                    if let entries = shelf.groups[name], let article = entries.first {
                        let count = shelf.recentUnread[name, default: 0]
                        showTile(name, episodes: entries, count > 0 ? "\(count)期未读" : article.podcastDateLabel)
                    }
                }
            }
            if !shelf.others.isEmpty {
                HStack {
                    Text("其他更新").fontWeight(.semibold)
                    Spacer()
                    Text("近7天未读").foregroundStyle(Theme.muted)
                }.font(.system(size: 13)).padding(.top, 26).padding(.bottom, 8)
                ForEach(shelf.others, id: \.self) { name in
                    Button { catalog.drill(name, workspace: ws) } label: {
                        HStack {
                            Text(name).lineLimit(1)
                            Spacer()
                            Text(shelf.recentUnread[name].map { "\($0)期" } ?? "—").tightDigits()
                                .foregroundStyle(Theme.muted).font(.system(size: 12))
                        }.frame(height: 38).contentShape(Rectangle())
                    }.help(name)
                }
            }
            rule.padding(.vertical, 14)
            DisclosureGroup("按主题浏览", isExpanded: $podcastTopicsExpanded) {
                if podcastTopicsExpanded {
                    let counts = shelf.topicCounts
                    ForEach(topics, id: \.self) { topic in
                        railItem(topic, counts[topic, default: 0], on: view.group == topic) {
                            ws.resetFilters()
                            catalog.view.group = topic
                        }
                    }
                }
            }
        }.frame(maxWidth: 244, alignment: .leading)
    }

    private func togglePin(_ name: String) {
        if !catalog.shows.contains(name) && catalog.shows.count >= 4 { catalog.directory = true }
        else { catalog.pin(name, podcast: true) }
    }

    private func showTile(_ name: String, episodes: [Article], _ caption: String) -> some View {
        Button { catalog.drill(name, workspace: ws) } label: {
            VStack(alignment: .leading, spacing: 7) {
                ShowArt(ws: ws, name: name, episodes: episodes).aspectRatio(1, contentMode: .fit)
                Text(caption).font(.system(size: 12)).foregroundStyle(Theme.muted)
            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }.help(name).accessibilityLabel(name + "，" + caption)
            .contextMenu {
                Button(catalog.shows.contains(name) ? "取消固定" : "固定节目") { togglePin(name) }
            }
    }
}

/// The programme whose summary or roundup is to be written.
struct ShowWritingRequest: Identifiable {
    let folder: String
    let roundup: Bool
    var id: String { folder + (roundup ? "#topics" : "") }
}

private struct PodcastChapterBackfill: View {
    let workspace: Workspace
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("补齐章节短标题").font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button("关闭") { dismiss() }
            }
            .buttonStyle(.automatic)
            .padding([.horizontal, .top], 20)
            ScrollView {
                ChapterBackfillView(workspace: workspace)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 20)
            }
        }
        .frame(minWidth: 340, idealWidth: 620, minHeight: 320, idealHeight: 580)
        .foregroundStyle(Theme.ink)
        .background(Theme.paper)
    }
}
