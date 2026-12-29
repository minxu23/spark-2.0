import SwiftUI

extension Workspace {
    func resumePodcastReading(_ article: Article) {
        // The local reader restores the full saved spot, including the edition and block offset.
        open(article)
    }
}

extension ShelfPage {
    func conferences(_ items: [Article], _ all: [Article]) -> some View {
        // The shelf hides summaries when it has talks. Bring back only summaries in the same scope.
        let shelfIDs = Set(all.map(\.id))
        let summaries = ws.articles.filter {
            !shelfIDs.contains($0.id) && $0.isMeetingSummary &&
                MeetingIndex.isVisible($0, place: ws.place, ownership: ws.ownership,
                                       folded: ws.jobs?.organization.entries[$0.id]?.folded == true)
        }
        let visible = all + summaries
        let matches = meetingSearching ? items : visible.filter { catalog.accepts($0, workspace: ws) }
        let index = MeetingIndex(matches, all: visible, searching: meetingSearching)
        return VStack(alignment: .leading, spacing: 0) {
            if !view.source.isEmpty {
                if let entries = index.all[view.source], let x = entries.first {
                    meetingDetail(x, entries, index)
                } else {
                    link("‹　返回会议书架") { catalog.back(ws) }
                    meetingEmpty("本届会议没有可见资料", canClear: false)
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack { conferenceFilters(visible); Spacer(); conferenceModes }
                    VStack(alignment: .leading, spacing: 8) {
                        ScrollView(.horizontal) { conferenceFilters(visible) }.scrollIndicators(.never)
                        conferenceModes
                    }
                }.padding(.bottom, 20)
                if index.editions.isEmpty {
                    scrolling { meetingEmpty("没有匹配的资料", canClear: hasMeetingFilters) }
                } else {
                    switch view.mode {
                    case "演讲":
                        scrolling {
                            if index.recent.isEmpty {
                                meetingEmpty("没有匹配的演讲", canClear: hasMeetingFilters)
                            } else { meetingRows(index.recent) }
                        }
                    case "年表": meetingTimeline(index)
                    case "目录", "封面": meetingArchive(index)
                    default: meetingHome(index)
                    }
                }
            }
        }
        .sheet(item: $meetingEditor) { selection in
            if let item = index.all[selection.id]?.first { MeetingNameEditor(ws: ws, item: item) }
        }
    }

    private func conferenceFilters(_ all: [Article]) -> some View {
        HStack(spacing: 10) {
            MediaShelfFilter(field: .year, values: orderedUnique(all.map(\.eventYear)).sorted(by: >),
                             selection: view.year) { year in change { $0.year = year } }
            MediaShelfFilter(field: .topic, values: topicsForShelf(all),
                             selection: view.group) { topic in change { $0.group = topic } }
            MediaShelfFilter(field: .series, values: orderedUnique(all.map(\.seriesName)).sorted(),
                             selection: view.family, aliases: catalog.meetingNames) { name in change { $0.family = name } }
            if hasMeetingFilters { link("清除筛选") { clearMeetingFilters() } }
            if ws.isLocal, ws.jobs != nil { MeetingButton(workspace: ws, articles: []) }
        }.fixedSize()
    }

    var meetingSearching: Bool {
        !ws.shelfQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var hasMeetingFilters: Bool {
        meetingSearching || !view.year.isEmpty || !view.group.isEmpty || !view.family.isEmpty
    }

    private func clearMeetingFilters() {
        ws.shelfQuery = ""
        change {
            $0.year = ""
            $0.group = ""
            $0.family = ""
            $0.meetingFormat = ""
        }
    }

    func meetingEmpty(_ title: String, canClear: Bool) -> some View {
        VStack(spacing: 14) {
            Text(title).foregroundStyle(Theme.muted)
            if canClear { link("清除筛选") { clearMeetingFilters() } }
        }.frame(maxWidth: .infinity).padding(.vertical, 50)
    }

    private var conferenceModes: some View {
        HStack(spacing: 0) {
            ForEach(["首页", "封面", "年表", "目录", "演讲"], id: \.self) { name in
                Button { change { $0.mode = name } } label: {
                    Text(name == "首页" ? "动态" : name)
                        .font(.system(size: 13, weight: view.mode == name ? .semibold : .regular))
                        .foregroundStyle(view.mode == name ? prefs.accent : Theme.muted)
                        .frame(width: 50, height: 28)
                        .background(view.mode == name ? Theme.soft : Color.clear, in: .rect(cornerRadius: 6))
                        .contentShape(Rectangle())
                }
                .accessibilityIdentifier("meeting.mode." + name)
                .accessibilityAddTraits(view.mode == name ? .isSelected : [])
            }
        }.padding(3).background(Theme.sidebar, in: .rect(cornerRadius: 9))
    }

    private func meetingHome(_ index: MeetingIndex) -> some View {
        let resume: Article? = if hasMeetingFilters {
            nil
        } else {
            index.resume(ws.recentlyRead, spots: ws.savedSpots)
                ?? index.recent.first { ws.savedSpots[$0.id]?.canResume == true }
        }
        let lead = hasMeetingFilters ? nil : (resume ?? index.recent.first)
        let rows = index.recent.filter { $0.id != lead?.id }
        return columns {
            if let lead {
                meetingBanner(lead, resuming: resume != nil)
                    .padding(.top, width >= 770 ? 6.5 : 0).padding(.bottom, 24)
            }
            HStack {
                Text(hasMeetingFilters ? "演讲" : "最近收录").font(.system(size: 18, weight: .bold))
                Spacer()
                if hasMeetingFilters {
                    Text("\(rows.count) 篇").foregroundStyle(Theme.muted)
                } else {
                    link("全部演讲") { change { $0.mode = "演讲" } }
                }
            }
            if rows.isEmpty {
                if lead == nil { meetingEmpty("没有匹配的演讲", canClear: hasMeetingFilters) }
            } else { meetingRows(rows) }
        } rail: {
            HStack {
                Text("近期会议").font(.system(size: 18, weight: .bold))
                Spacer()
                link("全部 \(index.editions.count) 场") { change { $0.mode = "封面" } }
            }.padding(.bottom, 16)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 92, maximum: 150), spacing: 16)], spacing: 18) {
                ForEach(index.editions.prefix(4)) { meetingTile($0, index) }
            }
            if index.editions.count > 4 {
                HStack {
                    Text("更多会议").bold()
                    Spacer()
                    link("查看目录") { change { $0.mode = "目录" } }
                }.padding(.top, 26).padding(.bottom, 6)
                ForEach(index.editions.dropFirst(4).prefix(5)) { item in
                    Button { openMeeting(item.edition) } label: {
                        HStack {
                            Text(MeetingIndex.title(item)).lineLimit(1)
                            Spacer()
                            Text(item.eventYear).font(.caption).foregroundStyle(Theme.muted)
                        }.frame(height: 36).contentShape(Rectangle())
                    }.help(item.edition)
                }
            }
        }
    }

    private func meetingBanner(_ item: Article, resuming: Bool) -> some View {
        let heading = resuming ? "接着读" : "最新收录"
        let percent = resuming ? ws.savedSpots[item.id]?.percent : nil
        let compact = width < 960
        return Button { ws.open(item) } label: {
            VStack(alignment: .leading, spacing: 10) {
                Text(heading + "　│　" + item.edition).font(.system(size: 13))
                    .foregroundStyle(Theme.ink.opacity(0.84)).lineLimit(1)
                Text(item.title).font(.system(size: compact ? 17 : 19, weight: .semibold))
                    .multilineTextAlignment(.leading).lineLimit(2)
                HStack(spacing: 12) {
                    Text(resuming ? "继续阅读" : "阅读演讲")
                        .foregroundStyle(prefs.accent.mix(with: Theme.ink, by: 0.22, in: .perceptual)).bold()
                    if let percent {
                        Capsule().fill(prefs.accent.opacity(0.16)).frame(width: 94, height: 4)
                            .overlay(alignment: .leading) {
                                Capsule().fill(prefs.signal).frame(width: 94 * CGFloat(percent) / 100, height: 4)
                            }
                        Text("\(percent)%").monospacedDigit()
                    }
                }.font(.system(size: 13))
            }
            .padding(20).padding(.trailing, compact ? 54 : 140)
            .frame(maxWidth: .infinity, minHeight: 132, alignment: .leading)
            .background(alignment: .trailing) {
                PodcastPattern(index: MeetingCover.pattern(item.seriesName), ink: prefs.accent, lead: true)
                    .frame(width: 180, height: 180).opacity(0.35).offset(x: compact ? 95 : 16)
            }
            .background { ShelfBannerBackground() }
            .clipShape(.rect(cornerRadius: 16)).contentShape(Rectangle())
        }.help(item.title).accessibilityIdentifier("meeting.lead.read")
    }

    @ViewBuilder func meetingRows(_ items: [Article]) -> some View {
        ForEach(items.prefix(view.limit)) { item in
            ShelfLine(ws: ws, item: item, number: catalog.order[item.id] ?? 0, previewItems: items).id(item.id)
        }
        more(items.count, "篇")
    }

    func openMeeting(_ edition: String) {
        catalog.drill(edition, workspace: ws)
    }

    func meetingTile(_ item: Article, _ index: MeetingIndex) -> some View {
        Button { openMeeting(item.edition) } label: {
            VStack(alignment: .leading, spacing: 7) {
                MeetingCover(item: item, title: catalog.meetingTitle(item.seriesName), catalog: catalog)
                Text(index.caption(item)).lineLimit(1).minimumScaleFactor(0.86).font(.system(size: 12)).foregroundStyle(Theme.muted)
            }.contentShape(Rectangle())
        }
        .accessibilityLabel([MeetingIndex.title(item), item.eventYear, index.caption(item)].filter { !$0.isEmpty }.joined(separator: "，"))
        .contextMenu { Button("编辑封面名称…") { meetingEditor = MeetingSelection(id: item.edition) } }
    }
}
