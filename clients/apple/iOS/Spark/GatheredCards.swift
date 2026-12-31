import SparkMobile
import SwiftUI

/// The one card of a page: the colour of the accent, white words, and a faint pattern that belongs to what it is about.
private struct Card<Content: View>: View {
    let gathering: Gathering
    var height = 212.0
    var pattern = 148.0
    /// How far the pattern reaches beyond the right edge.
    var shift = 12.0
    @ViewBuilder let content: Content
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .foregroundStyle(.white)
            .padding(.horizontal, 20).padding(.vertical, 18)
            .frame(maxWidth: .infinity, minHeight: height, alignment: .leading)
            .background {
                ZStack(alignment: .topTrailing) {
                    Color.tone(.accent)
                    // The accent of the dark is light, which white words would not stand on.
                    if scheme == .dark { Color(red: 0x10 / 255, green: 0x12 / 255, blue: 0x16 / 255).opacity(0.45) }
                    CardPattern(number: Gatherings.pattern(gathering.name, titles: (gathering.talks + gathering.shorts).map(\.item.title), of: CardPattern.count))
                        .frame(width: pattern, height: pattern).offset(x: shift, y: -10).opacity(0.16)
                }
            }
            .clipShape(.rect(cornerRadius: 26, style: .continuous))
            .contentShape(.rect)
    }
}

private let soft = Color.white.opacity(0.8)

struct MeetingCard: View {
    let gathering: Gathering

    var body: some View {
        Card(gathering: gathering) {
            if case let held = gathering.held(), !held.isEmpty { Text(held).font(.footnote).foregroundStyle(soft) }
            Spacer(minLength: 16)
            Text(simplified: gathering.title).font(.system(.title, weight: .bold)).lineLimit(2)
            HStack {
                Text("\(gathering.talks.count)个议题")
                Spacer()
                if !gathering.tracks.isEmpty { Text("\(gathering.tracks.count)个分会") }
            }
            .font(.footnote).foregroundStyle(soft).padding(.top, 12)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The newest episode of all. The name of its programme leads to the programme, the rest to the episode.
struct ShowCard: View {
    let show: Gathering
    let talk: Talk
    let openShow: () -> Void
    let read: () -> Void

    init(show: Gathering, talk: Talk, openShow: @escaping () -> Void, read: @escaping () -> Void) {
        (self.show, self.talk, self.openShow, self.read) = (show, talk, openShow, read)
    }

    var body: some View {
        Card(gathering: show) {
            Button(action: openShow) {
                HStack {
                    Text(simplified: show.title).fontWeight(.bold).lineLimit(1)
                    Spacer(minLength: 8)
                    Text("\(show.talks.count + show.shorts.count)期").foregroundStyle(soft).layoutPriority(1)
                    Image(systemName: "chevron.right").imageScale(.small).foregroundStyle(soft).accessibilityHidden(true)
                }
                .font(.footnote).frame(minHeight: 30).contentShape(.rect)
            }
            .buttonStyle(.plain)
            Spacer(minLength: 16)
            Button(action: read) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(simplified: talk.title).font(.system(.title2, weight: .bold)).lineLimit(2).multilineTextAlignment(.leading)
                    Text([Gatherings.day(talk.moment), Gatherings.length(talk.seconds)].filter { !$0.isEmpty }.joined(separator: "，")).font(.footnote).foregroundStyle(soft)
                }
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
    }
}

/// The card of the page of one meeting or one programme: its name, one paragraph, and the way to its summary.
struct HomeCard: View {
    let gathering: Gathering
    let kind: MediaIndex.Kind
    /// The paragraph with all its sentences, then with fewer.
    let words: [String]
    /// 「阅读节目总结」. Without a summary there is neither the line nor anything to tap.
    let summary: String
    let open: (() -> Void)?
    /// All grow by the same share when the person asks for larger type.
    @ScaledMetric(relativeTo: .body) private var unit = 1.0
    /// The folded Duo, the narrowest of all, has this paragraph a little smaller.
    @Environment(\.hasRail) private var isNarrowest

    /// The height of one line of the paragraph. As much stands free above it.
    private var line: CGFloat { (isNarrowest ? 21.0 : 23) * unit }

    /// The first of the paragraphs that stands in two lines, or else the shortest.
    private var paragraph: some View {
        let size = (isNarrowest ? 14.0 : 15) * unit, between = line - size * 1.2
        // Room for two lines and not for three.
        return AtMost(height: (isNarrowest ? 44.0 : 48) * unit) {
            ViewThatFits(in: .vertical) {
                ForEach(words, id: \.self) { one in
                    // A month and its day stay on one line.
                    Text(simplified: one.replacing(/\d+月\d+日/) { $0.0.map(String.init).joined(separator: "\u{2060}") })
                        .font(.system(size: size)).lineSpacing(between).multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    var body: some View {
        let isLong = gathering.title.count > 20
        let tablet = UIDevice.current.userInterfaceIdiom == .pad
        HStack(spacing: 16) {
            MediaArtwork(source: .init(name: gathering.title, kind: kind), kind: kind, permanent: true)
                .frame(width: isNarrowest ? 80 : tablet ? 146 : 104)
            VStack(alignment: .leading, spacing: 4) {
                Text(simplified: gathering.title).font(.system(size: (isLong ? 21 : 25) * unit, weight: .bold))
                    .lineLimit(unit > 1.4 ? nil : 2).multilineTextAlignment(.leading)
                    .accessibilityAddTraits(.isHeader)
                if tablet {
                    if kind == .podcast {
                        Text("\(gathering.talks.count + gathering.shorts.count) 期")
                            .font(.subheadline).foregroundStyle(Color.tone(.muted))
                    } else if !gathering.tracks.isEmpty {
                        Text("\(gathering.tracks.count) 个分会")
                            .font(.subheadline).foregroundStyle(Color.tone(.muted))
                    }
                }
                if !words.isEmpty { paragraph.padding(.top, 4) }
                if let open {
                    Button(action: open) {
                        HStack(spacing: 4) {
                            Text(summary).multilineTextAlignment(.leading)
                            Image(systemName: "chevron.right").imageScale(.small).accessibilityHidden(true)
                        }
                        .font(.system(size: 14 * unit, weight: .semibold))
                    }
                    .buttonStyle(RoomyButton())
                }
            }
            .foregroundStyle(Color.tone(.ink)).frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 10).padding(.top, tablet ? 7 : 0)
        .accessibilityElement(children: .contain).accessibilityIdentifier("media.detail")
    }
}

/// Twelve patterns of lines, dots and blocks, drawn in a square of 240. The prototype has the same ones.
private struct CardPattern: View {
    static let count = 12
    let number: Int

    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 240, y: size.height / 240)
            draw(&context)
        }
        .accessibilityHidden(true)
    }

    private func draw(_ context: inout GraphicsContext) {
        func white(_ opacity: Double) -> GraphicsContext.Shading { .color(.white.opacity(opacity)) }
        func dot(_ x: Double, _ y: Double, _ r: Double, _ opacity: Double) {
            context.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)), with: white(opacity))
        }
        func block(_ x: Double, _ y: Double, _ width: Double, _ height: Double, _ radius: Double, _ opacity: Double) {
            context.fill(Path(roundedRect: CGRect(x: x, y: y, width: width, height: height), cornerRadius: radius), with: white(opacity))
        }
        func line(_ path: Path, _ width: Double, _ opacity: Double) {
            context.stroke(path, with: white(opacity), style: StrokeStyle(lineWidth: width, lineCap: .round))
        }
        func path(_ points: [(Double, Double)]) -> Path {
            Path { path in
                path.move(to: CGPoint(x: points[0].0, y: points[0].1))
                for point in points.dropFirst() { path.addLine(to: CGPoint(x: point.0, y: point.1)) }
            }
        }
        switch number {
        case 0:
            dot(86, 120, 78, 0.55); dot(154, 120, 78, 0.55)
        case 1:
            for i in 0..<5 { block(14 + Double(i) * 44, 170 - Double(i) * 36, 34, 60 + Double(i) * 36, 17, 0.45 + Double(i) * 0.13) }
        case 2:
            for y in [40.0, 120, 200] { line(path([(14, y), (210, 120)]), 14, 0.6) }
            dot(210, 120, 24, 1)
        case 3:
            for (i, r) in [14.0, 40, 66, 92, 113].enumerated() {
                line(Path(ellipseIn: CGRect(x: 120 - r, y: 120 - r, width: 2 * r, height: 2 * r)), 11, 0.92 - Double(i) * 0.15)
            }
        case 4:
            for (x, end, y, opacity) in [(20.0, 200.0, 120.0, 0.38), (56, 184, 130, 0.5), (90, 150, 140, 0.9)] {
                let r = (end - x) / 2
                var arch = Path()
                arch.move(to: CGPoint(x: x, y: 200))
                arch.addLine(to: CGPoint(x: x, y: y))
                arch.addArc(center: CGPoint(x: x + r, y: y), radius: r, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
                arch.addLine(to: CGPoint(x: end, y: 200))
                arch.closeSubpath()
                context.fill(arch, with: white(opacity))
            }
        case 5:
            for (k, (r, n)) in [(42.0, 8), (76, 14), (108, 22)].enumerated() {
                for i in 0..<n {
                    let angle = Double(i) * 2 * .pi / Double(n)
                    dot(120 + r * cos(angle), 120 + r * sin(angle), 9, 0.9 - Double(k) * 0.2)
                }
            }
            dot(120, 120, 14, 1)
        case 6:
            for i in 0..<36 {
                let isLarge = [8, 15, 29].contains(i)
                dot(20 + Double(i % 6) * 40, 20 + Double(i / 6) * 40, isLarge ? 17 : 7, isLarge ? 1 : 0.6)
            }
        case 7:
            var quarter = Path()
            quarter.move(to: CGPoint(x: 16, y: 120))
            quarter.addLine(to: CGPoint(x: 16, y: 16))
            quarter.addArc(center: CGPoint(x: 16, y: 120), radius: 104, startAngle: .degrees(270), endAngle: .degrees(0), clockwise: false)
            quarter.closeSubpath()
            context.fill(quarter, with: white(0.9))
            context.fill(path([(128, 16), (224, 16), (224, 112)]), with: white(0.5))
            block(16, 128, 104, 96, 0, 0.45)
            var fan = Path()
            fan.move(to: CGPoint(x: 224, y: 128))
            fan.addArc(center: CGPoint(x: 128, y: 128), radius: 96, startAngle: .degrees(0), endAngle: .degrees(90), clockwise: false)
            fan.addLine(to: CGPoint(x: 128, y: 128))
            fan.closeSubpath()
            context.fill(fan, with: white(0.7))
        case 8:
            for (i, (indent, less)) in [(0.0, 40.0), (34, 34), (12, 70), (52, 52)].enumerated() {
                block(16 + indent, 24 + Double(i) * 52, 208 - less, 38, 19, 0.9 - Double(i) * 0.16)
            }
        case 9:
            line(Path(roundedRect: CGRect(x: 62, y: 62, width: 116, height: 116), cornerRadius: 18), 11, 0.9)
            block(92, 92, 56, 56, 8, 0.6)
            for v in [88.0, 120, 152] {
                for ends in [[(v, 56.0), (v, 22.0)], [(v, 184.0), (v, 218.0)], [(56.0, v), (22.0, v)], [(184.0, v), (218.0, v)]] { line(path(ends), 10, 0.55) }
            }
        case 10:
            for points in [[(40.0, 58.0), (112, 96), (196, 48)], [(112, 96), (86, 176), (176, 160), (112, 96)], [(176, 160), (196, 48)], [(86, 176), (30, 208)]] {
                line(path(points), 7, 0.5)
            }
            for (x, y, r) in [(40.0, 58.0, 14.0), (112, 96, 24), (196, 48, 17), (86, 176, 18), (176, 160, 13), (30, 208, 11)] { dot(x, y, r, 0.9) }
        default:
            for (y, opacity) in [(54.0, 0.85), (98, 0.72), (142, 0.59), (186, 0.46)] {
                var wave = Path()
                wave.move(to: CGPoint(x: 12, y: y))
                for i in 0..<4 {
                    let x = 12 + Double(i) * 54
                    // Up and down in turn, as the smooth curves of the drawing continue one another.
                    wave.addQuadCurve(to: CGPoint(x: x + 54, y: y), control: CGPoint(x: x + 27, y: i % 2 == 0 ? y - 44 : y + 44))
                }
                line(wave, 11, opacity)
            }
        }
    }
}

/// Offers what it holds this much height and no more, and is as tall as what that takes.
private struct AtMost: Layout {
    let height: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: height)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: height))
    }
}
