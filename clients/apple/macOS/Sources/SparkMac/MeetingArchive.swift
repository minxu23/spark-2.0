import Foundation
import SwiftUI

extension ShelfPage {
    func meetingArchive(_ index: MeetingIndex) -> some View {
        let grid = view.mode == "封面"
        let grouped = Dictionary(grouping: index.editions, by: \.eventYear)
        let wide = width >= 940 && index.years.count > 1
        return ScrollViewReader { proxy in
            VStack(alignment: .leading, spacing: 12) {
                if !wide, index.years.count > 1 {
                    ScrollView(.horizontal) {
                        HStack {
                            ForEach(index.years, id: \.self) { year in
                                link(year.isEmpty ? "年份未知" : year + " 年") {
                                    proxy.scrollTo("year:" + year, anchor: .top)
                                }
                            }
                        }
                    }.scrollIndicators(.never)
                }
                HStack(alignment: .top, spacing: 36) {
                    scrolling {
                        ForEach(index.years, id: \.self) { year in
                            MeetingYearSection(page: self, year: year, matches: grouped[year] ?? [],
                                               grid: grid, index: index)
                                .id("year:" + year)
                        }
                    }
                    if wide {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("按年份浏览").fontWeight(.semibold)
                            ScrollView {
                                ForEach(index.years, id: \.self) { year in
                                    railItem(year.isEmpty ? "年份未知" : year + " 年", grouped[year]?.count ?? 0, on: false) {
                                        proxy.scrollTo("year:" + year, anchor: .top)
                                    }
                                }
                            }
                        }.frame(width: 135)
                    }
                }
            }
        }
    }

    func meetingTimeline(_ index: MeetingIndex) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("会议系列").font(.system(size: 18, weight: .bold))
                Text("\(index.series.count) 个").foregroundStyle(Theme.muted)
                Spacer()
                Text("各届收录篇数").foregroundStyle(Theme.muted)
            }
            GeometryReader { space in
                let title = min(265, max(144, space.size.width * 0.25))
                let cell = max(80, (space.size.width - title) / CGFloat(max(1, index.years.count)))
                ScrollViewReader { proxy in
                    ScrollView(.horizontal) {
                        timelineRows(index, titleWidth: title, cellWidth: cell)
                            .frame(width: title + cell * CGFloat(index.years.count), height: space.size.height)
                    }
                    .onAppear {
                        let anchor = MeetingTimelineAnchor(view.anchor ?? catalog.scrollID)
                        if let year = anchor.year, index.years.contains(year) {
                            proxy.scrollTo(MeetingTimelineColumn(year: year), anchor: .leading)
                        }
                    }
                    .onScrollGeometryChange(for: String?.self) { geometry in
                        let offset = geometry.contentOffset.x + geometry.contentInsets.leading
                        guard offset > 1 else { return nil }
                        let column = Int(max(0, (offset - title) / cell).rounded())
                        return index.years.indices.contains(column) ? index.years[column] : index.years.last
                    } action: { _, year in
                        guard view.mode == "年表", view.source.isEmpty else { return }
                        var anchor = MeetingTimelineAnchor(catalog.scrollID)
                        anchor.year = year
                        catalog.scrollID = anchor.id
                    }
                }
            }
        }
    }

    private func timelineRows(_ index: MeetingIndex, titleWidth: CGFloat, cellWidth: CGFloat) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
                Section {
                    ForEach(index.series, id: \.self) { name in
                        HStack(spacing: 0) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(name).font(.system(size: 15, weight: .semibold)).lineLimit(2)
                                Text(index.topics[name] ?? "").foregroundStyle(Theme.muted).font(.caption).lineLimit(1)
                            }.frame(width: titleWidth, alignment: .leading).help(name)
                            ForEach(index.years, id: \.self) { year in
                                timelineCell(name, year: year, count: index.counts[name]?[year])
                                    .frame(width: cellWidth)
                            }
                        }
                        .frame(minHeight: 64)
                        .overlay(alignment: .bottom) { rule }
                        .id(name)
                    }
                } header: {
                    HStack(spacing: 0) {
                        Text("会议与主题").frame(width: titleWidth, alignment: .leading)
                        ForEach(index.years, id: \.self) { year in
                            Text(year.isEmpty ? "年份未知" : year).frame(width: cellWidth)
                                .id(MeetingTimelineColumn(year: year))
                        }
                    }.foregroundStyle(Theme.muted).frame(height: 38).background(Theme.paper)
                }
            }.scrollTargetLayout()
        }
        .scrollPosition(id: Binding(get: { MeetingTimelineAnchor(catalog.scrollID).series }, set: { series in
            guard view.mode == "年表", view.source.isEmpty else { return }
            var anchor = MeetingTimelineAnchor(catalog.scrollID)
            anchor.series = series
            catalog.scrollID = anchor.id
        }), anchor: .top)
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top < 1 } action: { _, top in
            guard view.mode == "年表", view.source.isEmpty else { return }
            catalog.atTop = top
        }
    }

    @ViewBuilder private func timelineCell(_ name: String, year: String, count: Int?) -> some View {
        if let count {
            let edition = year.isEmpty ? name : name + " · " + year
            Button {
                var anchor = MeetingTimelineAnchor(catalog.scrollID)
                if catalog.atTop { anchor.series = nil }
                catalog.scrollID = anchor.id
                catalog.atTop = anchor.id == nil
                openMeeting(edition)
            } label: {
                VStack(spacing: 5) {
                    Text("\(count)").monospacedDigit()
                    Capsule().fill(Theme.muted.opacity(0.32)).frame(width: min(72, CGFloat(count) * 3 + 8), height: 3)
                }.frame(maxWidth: .infinity, minHeight: 48).contentShape(Rectangle())
            }.help(edition).accessibilityLabel("\(edition)，\(count) 篇资料")
        } else { Text("—").foregroundStyle(Theme.muted) }
    }
}

private struct MeetingTimelineColumn: Hashable {
    let year: String
}

/// The catalog saves this pair as one scroll ID when navigating to an edition.
struct MeetingTimelineAnchor: Codable {
    var series: String?
    var year: String?

    init(_ id: String?) {
        if let id, let decoded = try? JSONDecoder().decode(Self.self, from: Data(id.utf8)) {
            self = decoded
        }
    }

    var id: String? {
        guard series != nil || year != nil, let data = try? JSONEncoder().encode(self) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}
