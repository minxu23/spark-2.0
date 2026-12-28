import SparkCore
import SparkMobile
import SwiftUI

/// The iPad shelf and the selected programme/meeting use the same textual directory.
/// The full directory remains a gallery. Selection always uses the original group name.
struct MediaSidebar: View {
    let kind: MediaIndex.Kind
    let groups: [Gathering]
    let recent: [MediaIndex.Entry]
    let generation: Int
    let lead: ShelfItem.Key?
    var current: String?
    var compact = false
    var narrow = false
    let directory: () -> Void
    let open: (Talk) -> Void

    @Environment(Place.self) private var place
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var batch = 0
    @State private var suggestions = [MediaIndex.Entry]()

    private var meetings: Bool { kind == .meeting }
    private var heading: String {
        if current != nil { return meetings ? "其他会议" : "其他节目" }
        return meetings ? "我的会议" : "我的播客"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if current != nil { recommendations }
            let others = groups.lazy.filter { $0.name != current }
            if !others.isEmpty {
                HStack {
                    Text(heading).font(.headline)
                    Spacer()
                    Button("全部 ›", action: directory)
                        .accessibilityIdentifier("media.directory")
                        .font(.subheadline).foregroundStyle(Color.tone(.accent)).frame(minHeight: 44)
                }
                ForEach(Array(others.prefix(compact ? 4 : 6))) { group in
                    sourceRow(group)
                }
            }
            if current == nil { recommendations }
        }
        .foregroundStyle(Color.tone(.ink))
        .buttonStyle(.plain)
        .task(id: RecommendationKey(lead: lead, group: current, generation: generation)) {
            batch = 0
            suggestions = MediaIndex.recommendations(recent, lead: lead, excluding: current.flatMap { name in groups.first { $0.name == name }?.title })
        }
    }

    private struct RecommendationKey: Equatable {
        let lead: ShelfItem.Key?
        let group: String?
        let generation: Int
    }

    private func sourceRow(_ group: Gathering) -> some View {
        let source = MediaIndex.Source(name: group.title, kind: kind)
        let count = meetings ? "\(group.talks.count) 个议题" : "\(group.talks.count + group.shorts.count) 期"
        return Button {
            if meetings { place.steps.meeting = group.name } else { place.steps.show = group.name }
        } label: {
            ViewThatFits(in: .horizontal) {
                if !meetings || !narrow {
                    HStack(spacing: 5) {
                        Text(simplified: source.series).font(.callout)
                        if !source.year.isEmpty { Text(verbatim: source.year).font(.footnote).foregroundStyle(Color.tone(.muted)) }
                        Spacer(minLength: 5)
                        Text(count).font(.caption).monospacedDigit().foregroundStyle(Color.tone(.muted))
                    }.fixedSize(horizontal: false, vertical: true)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(simplified: source.series).font(.subheadline).lineLimit(textSize.isAccessibilitySize ? nil : 2)
                    Text([source.year, count].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(Color.tone(.muted))
                }
            }
            .frame(maxWidth: .infinity, minHeight: textSize.isAccessibilitySize ? 44 : 36, alignment: .leading)
            .contentShape(.rect)
        }
        .accessibilityLabel(group.title + "，" + count)
        .accessibilityIdentifier("media.source." + group.title)
    }

    @ViewBuilder private var recommendations: some View {
        if !suggestions.isEmpty {
            if current == nil { Divider().padding(.top, 14).padding(.bottom, 12) }
            HStack {
                Text(current == nil ? "相关推荐" : "推荐阅读").font(.headline)
                Spacer()
                if suggestions.count > 3 {
                    Button("换一批") { batch = (batch + 3) % suggestions.count }
                        .foregroundStyle(Color.tone(.accent)).font(.subheadline)
                        .accessibilityIdentifier("media.rotate")
                }
            }.frame(minHeight: 44)
            let shown = (0..<min(3, suggestions.count)).map { suggestions[(batch + $0) % suggestions.count] }
            ForEach(shown) { entry in
                Button { open(entry.talk) } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(simplified: entry.talk.title).font(.callout.weight(.semibold))
                            .foregroundStyle(Color.tone(.ink)).lineLimit(textSize.isAccessibilitySize ? nil : 2)
                        Text(simplified: [entry.source, meetings ? "" : Gatherings.length(entry.talk.seconds)]
                            .filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.footnote).foregroundStyle(Color.tone(.muted))
                    }
                    .multilineTextAlignment(.leading).padding(.vertical, 13)
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
                }
                .accessibilityIdentifier("media.recommendation")
                if entry.id != shown.last?.id { Divider() }
            }
            if current != nil { Divider().padding(.vertical, 12) }
        }
    }
}
