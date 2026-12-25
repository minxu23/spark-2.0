import SparkMobile
import SwiftUI

/// The words of the cloud and where they stand, as in Spark 1.0 (`TagViews.swift`). The same tags always stand in the same places.
struct TopicCloud {
    struct Word: Identifiable {
        let topic: Topics.Topic
        let size: CGFloat
        let isHeavy: Bool
        /// The first third stands out most.
        let tier: Int
        var frame: CGRect
        var id: String { topic.name }
    }

    static let most = 63
    private static let sizes: ClosedRange<CGFloat> = 13...30, margin: CGFloat = 12
    private(set) var words = [Word]()
    private(set) var height: CGFloat = 0

    /// `topics` begin with those of most articles. Every word goes outward from the middle until it has room.
    init(_ topics: [Topics.Topic], width: CGFloat) {
        guard width > 0 else { return }
        let share = min(1, width * width / (350 * 350)), chosen = Array(topics.prefix(max(1, Int(CGFloat(Self.most) * share))))
        guard let low = chosen.last.map({ sqrt(Double($0.count)) }), let high = chosen.first.map({ sqrt(Double($0.count)) }) else { return }
        let scale = min(1.6, max(1, width / 400)), stretch: CGFloat = width > 500 ? 2.2 : 1.3
        for (place, topic) in chosen.enumerated() {
            let part = high > low ? CGFloat((sqrt(Double(topic.count)) - low) / (high - low)) : 0.5
            let size = scale * (Self.sizes.lowerBound + (Self.sizes.upperBound - Self.sizes.lowerBound) * part), isHeavy = place < (chosen.count + 7) / 8
            let text = (topic.name as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: size, weight: isHeavy ? .medium : .regular)])
            let box = CGSize(width: ceil(text.width) + 2, height: ceil(size * 1.15))
            // It still stands in the list of all tags.
            guard box.width <= width else { continue }
            var angle: CGFloat = 0
            while 2 * angle <= 6 * width {
                let frame = CGRect(x: width / 2 + stretch * 2 * angle * cos(angle) - box.width / 2, y: 2 * angle * sin(angle) - box.height / 2, width: box.width, height: box.height)
                if frame.minX >= 0, frame.maxX <= width, !words.contains(where: { $0.frame.insetBy(dx: -4, dy: -1).intersects(frame) }) {
                    words.append(Word(topic: topic, size: size, isHeavy: isHeavy, tier: place * 3 / chosen.count, frame: frame))
                    break
                }
                angle += 4 / max(2 * angle, 8)
            }
        }
        guard let top = words.map(\.frame.minY).min(), let bottom = words.map(\.frame.maxY).max() else { return }
        for index in words.indices { words[index].frame.origin.y += Self.margin - top }
        height = bottom - top + 2 * Self.margin
    }
}

/// Stands on its own: give it the topics, those of most articles first, and say what a word opens. The words keep their size, so with
/// very large letters whoever shows it shows the list of topics instead.
struct TopicCloudView: View {
    let topics: [Topics.Topic]
    let open: (String) -> Void
    @State private var width: CGFloat = 0

    var body: some View {
        let cloud = TopicCloud(topics.filter { $0.count >= SparkTags.least }, width: width)
        // Measured beside the words, or they would keep the row as wide as it was before the phone was turned.
        Color.clear.frame(height: cloud.height).frame(maxWidth: .infinity)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .overlay(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    ForEach(cloud.words) { word in
                        Button { open(word.topic.name) } label: {
                            Text(verbatim: word.topic.name).font(.system(size: word.size, weight: word.isHeavy ? .medium : .regular)).lineLimit(1).fixedSize()
                                .foregroundStyle(Color.tone(word.tier == 0 ? .accent : word.tier == 1 ? .ink : .muted))
                                .frame(minWidth: 44).contentShape(.rect)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("\(word.topic.name)，\(word.topic.count) 篇")
                        .position(x: word.frame.midX, y: word.frame.midY)
                    }
                }
                .frame(width: width, height: cloud.height)
            }
    }
}
