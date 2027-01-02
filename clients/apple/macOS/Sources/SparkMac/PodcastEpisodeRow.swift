import SparkMobile
import SwiftUI

struct PodcastEpisodeRow: View {
    let ws: Workspace
    let item: Article
    var previewItems: [Article] = []
    @Environment(ReaderPreferences.self) private var prefs
    @State private var hovered = false
    @FocusState private var focused: Bool

    var body: some View {
        let read = ws.isRead(item)
        let hasTrack = item.track(ws.local) != nil
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 7) {
                Button { ws.open(item) } label: {
                    Text(item.title).font(.system(size: 16, weight: read ? .regular : .semibold))
                        .foregroundStyle(hovered ? prefs.accent : read ? Theme.muted : Theme.ink)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .focused($focused)
                .help(item.title)
                metadata(hasTrack: hasTrack)
                if !ws.catalog.view.hidePodcastSummary && !item.summary.isEmpty && item.summary != item.title {
                    Text(item.summary).font(.system(size: 14)).foregroundStyle(Theme.muted).lineLimit(2)
                }
            }
            .multilineTextAlignment(.leading)
            VStack(alignment: .trailing, spacing: 8) {
                Text(item.podcastDateLabel).font(.system(size: 12)).foregroundStyle(Theme.muted)
                HStack(spacing: 6) {
                    if hasTrack {
                        let playing = ws.catalog.audio.active == item.id && ws.catalog.audio.playing
                        Button(playing ? "暂停" : "播放", systemImage: playing ? "pause.fill" : "play.fill") {
                            ws.catalog.audio.toggle(item, library: ws.local)
                        }.labelStyle(.iconOnly).frame(width: 24, height: 29).foregroundStyle(prefs.accent)
                    }
                    Button("单集速读", systemImage: "doc.text.magnifyingglass") { ws.catalog.preview(item, in: previewItems) }
                        .labelStyle(.iconOnly).foregroundStyle(Theme.muted).help("单集速读")
                    MaterialButton(workspace: ws, article: item)
                }
                .opacity(hovered || focused || ws.selection.contains(item.id) || ws.catalog.audio.active == item.id ? 1 : 0)
            }.fixedSize()
        }
        .padding(.vertical, 18)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .contextMenu { PodcastEpisodeMenu(ws: ws, item: item) }
        .overlay(alignment: .bottom) { Theme.rule.frame(height: 1) }
    }

    private func metadata(hasTrack: Bool) -> some View {
        let inShow = !ws.catalog.view.source.isEmpty
        let name = inShow ? item.meta.speaker : item.showName
        let elapsed = hasTrack ? ws.catalog.audio.elapsed(item) : 0
        return HStack(spacing: 7) {
            if !name.isEmpty {
                if inShow {
                    Text(name)
                } else {
                    Button(name) { ws.catalog.drill(name, workspace: ws) }
                        .foregroundStyle(prefs.accent)
                        .help("查看节目：\(name)")
                }
            }
            if item.meta.seconds > 0 {
                Text((name.isEmpty ? "" : "·   ") + "\(item.meta.seconds / 60)分钟").fixedSize().tightDigits()
            }
            if elapsed >= 1 {
                let stamp = ShelfPlayer.stamp(elapsed)
                if !name.isEmpty || item.meta.seconds > 0 { Text("·") }
                Button("已听 " + stamp) {
                    let audio = ws.catalog.audio
                    audio.toggle(item, library: ws.local, start: audio.elapsed(item))
                }
                .foregroundStyle(prefs.accent)
                .accessibilityLabel("从\(stamp)继续收听")
                .fixedSize()
            }
        }.font(.system(size: 12)).foregroundStyle(Theme.muted).lineLimit(1)
    }
}

struct PodcastEpisodeMenu: View {
    let ws: Workspace
    let item: Article
    @Environment(EpisodeSupplementMenu.self) private var episodeMenu: EpisodeSupplementMenu?

    var body: some View {
        if item.track(ws.local) != nil {
            Button(ws.catalog.audio.active == item.id && ws.catalog.audio.playing ? "暂停" : "播放") {
                ws.catalog.audio.toggle(item, library: ws.local)
            }
        }
        Button(ws.later.contains(item.id) ? "取消稍后再读" : "稍后再读") { ws.toggleFlag(item, star: false) }
        Button(ws.stars.contains(item.id) ? "取消星标" : "星标") { ws.toggleFlag(item, star: true) }
        Button(ws.selection.contains(item.id) ? "从本次复盘移除" : "加入本次复盘") { ws.toggleMaterial(item) }
        if let url = item.meta.episodeURL { Link("原节目", destination: url) }
        ShareArticleButton(ws: ws, x: item)
        episodeMenu?.buttons(for: item, in: ws)
        TrashArticleButton(ws: ws, x: item)
    }
}
