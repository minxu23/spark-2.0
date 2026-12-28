import SwiftUI

struct MeetingCover: View {
    let item: Article
    let title: MeetingCoverName
    var permanent = false
    var catalog: ShelfCatalog? = nil
    @State private var hovered = false
    @Environment(\.isFocused) private var focused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func pattern(_ series: String) -> Int { MeetingArtwork.pattern(series) }

    func face(hovered: Bool, focused: Bool) -> SquareCover {
        let series = item.seriesName
        let year = item.eventYear
        let index = Self.pattern(series)
        let rgb = catalog?.meetingColors[series] ?? Meeting.coverRGB(series)
        let color = Color(.sRGB, red: Double(rgb >> 16) / 255, green: Double(rgb >> 8 & 255) / 255,
                          blue: Double(rgb & 255) / 255)
        return SquareCover(title: title.text, size: title.size, index: index, color: color,
                           year: year.isEmpty ? "年份未知" : year + " 年", revealed: permanent || hovered || focused)
    }

    var body: some View {
        face(hovered: hovered, focused: focused)
            .aspectRatio(1, contentMode: .fit)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: hovered || focused)
            .onHover { hovered = $0 }
            .task(id: catalog?.summarySites[item.seriesName]) {
                catalog?.resolveSummaryBrand(item.seriesName)
            }
            .accessibilityLabel(item.edition)
            .help(item.edition)
    }
}
