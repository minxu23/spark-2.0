import SwiftUI

struct PodcastCover: View {
    let name: String
    let index: Int
    let background: UInt32
    let revealed: Bool

    private var title: String {
        if index == 8 { return "The Diary\nOf A CEO" }
        return name.replacing(/\s+podcast$/.ignoresCase(), with: "")
    }

    var body: some View {
        let nameSize: CGFloat = title.count > 12 ? 18 : title.count > 7 ? 20 : 24
        SquareCover(title: title, size: nameSize, index: index,
                    color: Theme.adaptive(background, background), revealed: revealed)
            .accessibilityLabel(name)
    }
}
