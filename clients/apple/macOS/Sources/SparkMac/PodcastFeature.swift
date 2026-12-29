import SwiftUI

struct InlinePodcastPlayerID: PreferenceKey {
    static let defaultValue: String? = nil

    static func reduce(value: inout String?, nextValue: () -> String?) {
        value = nextValue() ?? value
    }
}

struct PodcastFeature: View {
    let ws: Workspace
    let lead: ShelfCatalog.PodcastLead
    let width: CGFloat
    @Environment(ReaderPreferences.self) private var prefs
    @State private var hovered = false

    private var episode: Article { lead.article }
    private var secondaryInk: Color { Theme.ink.opacity(0.84) }

    private var actionInk: Color { prefs.accent.mix(with: Theme.ink, by: 0.22, in: .perceptual) }

    private var playingOrListening: Bool {
        switch lead {
        case .playing, .listen: true
        case .reading, .latest: false
        }
    }

    var body: some View {
        let compact = width < 520
        let side: CGFloat = compact ? 112 : width < 745 ? 164 : 190
        let shape = RoundedRectangle(cornerRadius: 16)
        let leading: CGFloat = compact ? 16 : 24
        let trailing: CGFloat = compact ? 86 : width < 745 ? 136 : 176
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Text(lead.heading).fontWeight(.semibold).fixedSize()
                    Rectangle().fill(secondaryInk.opacity(0.4)).frame(width: 1, height: 12)
                    Button(episode.showName) { ws.catalog.drill(episode.showName, workspace: ws) }
                        .foregroundStyle(secondaryInk)
                        .help("查看节目：\(episode.showName)")
                    if !compact {
                        Text("·   " + episode.podcastDateLabel).foregroundStyle(secondaryInk).fixedSize()
                    }
                }.lineLimit(1).font(.system(size: 13))
                Button {
                    ws.resumePodcastReading(episode)
                } label: {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(episode.title)
                            .font(.system(size: compact ? 17 : 19, weight: .semibold))
                            .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        if !playingOrListening { readingControls }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .help(episode.title)
                .accessibilityIdentifier("podcast.lead.read")
            }
            .multilineTextAlignment(.leading)
            .padding(.leading, leading)
            .padding(.trailing, trailing)
            .padding(.top, 18)
            .padding(.bottom, playingOrListening ? 0 : 18)
            .frame(maxWidth: .infinity, minHeight: playingOrListening ? nil : 132, alignment: .leading)
            if playingOrListening {
                HStack(spacing: 14) {
                    ShelfPlayer(workspace: ws, article: episode, mini: true).frame(maxWidth: 310)
                        .preference(key: InlinePodcastPlayerID.self, value: episode.id)
                    Button("读文稿") { ws.open(episode) }.foregroundStyle(actionInk).fixedSize()
                }
                .padding(.leading, leading)
                .padding(.trailing, trailing)
                .padding(.bottom, 18)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 132, alignment: .leading)
        .background(alignment: .trailing) {
            PodcastPattern(index: ShowArt.artworkIndex(episode.showName, catalog: ws.catalog),
                           ink: prefs.accent, lead: true)
                .frame(width: side, height: side)
                .opacity(0.35)
                .offset(x: compact ? 38 : width < 745 ? 34 : 16)
        }
        .background { ShelfBannerBackground() }
        .clipShape(shape)
        .overlay(alignment: .topTrailing) {
            if hovered || ws.selection.contains(episode.id) {
                MaterialButton(workspace: ws, article: episode)
                    .background(Theme.soft, in: Circle()).padding(8)
            }
        }
        .onHover { hovered = $0 }
        .contextMenu { PodcastEpisodeMenu(ws: ws, item: episode) }
    }

    private var readingControls: some View {
        HStack(spacing: 14) {
            if case .reading = lead {
                Text("继续阅读").foregroundStyle(actionInk).fontWeight(.semibold)
                if let percent = ws.savedSpots[episode.id]?.percent {
                    Capsule().fill(prefs.accent.opacity(0.16))
                        .frame(width: 105, height: 4)
                        .overlay(alignment: .leading) {
                            Capsule().fill(prefs.signal).frame(width: 105 * CGFloat(percent) / 100)
                        }
                        .accessibilityHidden(true)
                    Text("\(percent)%").foregroundStyle(secondaryInk).monospacedDigit()
                }
            } else {
                Text("读文稿").foregroundStyle(actionInk).fontWeight(.semibold)
                if episode.meta.seconds > 0 {
                    Text("\(episode.meta.seconds / 60) 分钟").foregroundStyle(secondaryInk)
                }
            }
        }.font(.system(size: 13))
    }
}
