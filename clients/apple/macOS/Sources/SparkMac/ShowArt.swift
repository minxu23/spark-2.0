import SwiftUI

struct ShowArt: View {
    let ws: Workspace
    let name: String
    let episodes: [Article]
    var permanent = false
    @State private var sampled: UInt32?
    @State private var hovered = false
    @Environment(\.isFocused) private var focused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct ArtworkID: Equatable {
        let library: LibraryLocation?
        let path: String?
        let inode: UInt64?
        let source: PodcastArtworkSource?
    }

    static let names=["声东击西","硅谷 101","知行小酒馆","科技早知道","忽左忽右","无人知晓"]
    static func variantIndex(_ name:String,catalog:ShelfCatalog) -> Int {
        names.firstIndex(of:name) ?? 6 + (catalog.artwork[name] ?? 0)
    }

    // Keep the same drawing in the small cover and the wide lead card.
    static func artworkIndex(_ name: String, catalog: ShelfCatalog) -> Int {
        switch name.lowercased().filter({ !$0.isWhitespace }) {
        case "硅谷101": return 1
        case "semianalysis", "semianalysisweekly": return 6
        case "hubermanlab", "hubermanlabpodcast": return 7
        case "thediaryofaceo", "thediaryofaceowithstevenbartlett": return 8
        default:
            let index = variantIndex(name, catalog: catalog)
            return index < names.count ? index : index + 3
        }
    }

    var body: some View {
        let index = Self.artworkIndex(name, catalog: ws.catalog)
        let approved = PodcastCoverColor.approved(index)
        let reveal = permanent || hovered || focused
        let asset = approved == nil ? episodes.lazy.compactMap {
            $0.attachment($0.meta.cover, library: ws.local, type: "image/")
        }.first : nil
        let source = approved == nil && ws.isLocal
            ? PodcastArtworkSource.match(name: name, episodes: episodes, subscriptions: ws.jobs?.subscriptions ?? [])
            : nil
        let request = ArtworkID(library: ws.local?.location, path: asset?.path, inode: asset?.inode, source: source)
        return PodcastCover(name: name, index: index,
                            background: approved ?? sampled ?? PodcastCoverColor.fallback(name), revealed: reveal)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: reveal)
            .onHover { hovered = $0 }
            .task(id: request) {
                sampled = nil
                if let asset, let color = await PodcastCoverColor.sample(asset), !Task.isCancelled {
                    sampled = color
                } else if let source, !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(350))
                    guard !Task.isCancelled else { return }
                    let color = await ws.catalog.remoteColor(source)
                    if !Task.isCancelled { sampled = color }
                }
            }
    }
}
