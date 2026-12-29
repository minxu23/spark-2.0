import SwiftUI

extension ShelfPage {
    func meetingDetail(_ x: Article, _ entries: [Article], _ index: MeetingIndex) -> some View {
        let detail = index.detail(x.edition, format: view.meetingFormat, searching: meetingSearching,
                                  order: catalog.order, seen: Set(entries.filter { ws.isRead($0) }.map(\.id)))
        let history = index.all.values.compactMap(\.first).filter { $0.seriesName == x.seriesName }
            .sorted { $0.eventYear > $1.eventYear }
        let resume = MeetingIndex.resume(detail.shown, history: ws.recentlyRead, spots: ws.savedSpots)
        return VStack(alignment: .leading, spacing: 18) {
            HStack {
                link("‹　返回会议书架") { catalog.back(ws) }
                Spacer()
                if ws.isLocal, ws.jobs != nil {
                    MeetingButton(workspace: ws, articles: entries)
                    MeetingSummaryButton(workspace: ws, articles: detail.sessions)
                        .disabled(detail.sessions.isEmpty)
                }
            }
            columns {
                HStack(spacing: 21) {
                    MeetingCover(item: x, title: catalog.meetingTitle(x.seriesName), permanent: true, catalog: catalog)
                        .frame(width: width < 940 ? 100 : 132)
                    VStack(alignment: .leading, spacing: 7) {
                        Text([index.subject(x), x.eventYear].filter { !$0.isEmpty }.joined(separator: "　·　"))
                            .foregroundStyle(Theme.muted)
                        Text(MeetingIndex.title(x)).font(.system(size: 23, weight: .bold)).fixedSize(horizontal: false, vertical: true)
                        Text("\(entries.count) 篇资料　·　已读 \(detail.readCount) 篇演讲").foregroundStyle(Theme.muted)
                        HStack {
                            if let resume {
                                link("继续阅读") { ws.open(resume) }
                            } else if let first = detail.shown.first {
                                link("从第一篇开始") { ws.open(first) }
                            }
                            link("编辑封面名称") { meetingEditor = MeetingSelection(id: x.edition) }
                        }
                    }
                }.padding(.bottom, 26)
                if let summary = detail.summary {
                    Button { ws.open(summary) } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("大会总结").font(.headline)
                                Spacer()
                                Text("阅读全文").foregroundStyle(prefs.accent)
                            }
                            Text(summary.summary.isEmpty ? summary.title : summary.summary)
                                .multilineTextAlignment(.leading).lineLimit(3).lineSpacing(4)
                        }.padding(18).background(Theme.sidebar, in: .rect(cornerRadius: 12))
                    }.padding(.bottom, 24)
                }
                if detail.showSessions {
                    heading(view.meetingFormat.isEmpty ? "会议演讲" : view.meetingFormat, "\(detail.shown.count) 篇") {
                        if !view.meetingFormat.isEmpty {
                            link("全部类型") { change { $0.meetingFormat = "" } }
                        }
                    }
                    if detail.shown.isEmpty {
                        meetingEmpty("没有匹配的演讲", canClear: detail.filtering)
                    } else { meetingRows(detail.shown) }
                }
                if !detail.sections.isEmpty {
                    heading("总结与小结", "\(detail.sections.count) 篇") { EmptyView() }.padding(.top, 24)
                    ForEach(detail.sections) { item in details(item).id(item.id) }
                }
            } rail: {
                heading("同系列会议") { EmptyView() }.padding(.bottom, 10)
                ForEach(history) { item in
                    railItem(item.eventYear.isEmpty ? "年份未知" : item.eventYear + " 年",
                             index.all[item.edition]?.count ?? 0, on: item.edition == x.edition) {
                        openMeeting(item.edition)
                    }
                }
                if !detail.formats.isEmpty {
                    heading("按类型查看") { EmptyView() }.padding(.top, 25).padding(.bottom, 10)
                    ForEach([""] + detail.formats, id: \.self) { format in
                        let count = format.isEmpty ? detail.sessions.count : detail.sessions.count { $0.meta.format == format }
                        railItem(format.isEmpty ? "全部" : format, count, on: view.meetingFormat == format) {
                            change { $0.meetingFormat = format }
                        }
                    }
                }
            }
        }
    }
}
