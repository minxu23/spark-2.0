import SparkCore
import SparkMobile
import SwiftUI

/// The evidence of a judgement as a bundle of threads. The numbers beside it say the same, so nobody has to see it.
struct EvidencePicture: View {
    let evidence: [Bool]
    var seed = 2.0

    /// A pale tint of the accent on the blue, the accent itself in the dark.
    private static var colour: Color {
        let palette = appearance.palette, accent = UIColor.tone(.accent, of: palette)
        return Color(UIColor { traits in
            let accent = accent.resolvedColor(with: traits)
            guard traits.userInterfaceStyle != .dark else { return accent }
            let pale: (CGFloat, CGFloat, CGFloat) = palette == .forest ? (0xD3, 0xEF, 0xE2) : (0xCF, 0xE0, 0xFF)
            var (red, green, blue, alpha): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
            accent.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
            func mix(_ one: CGFloat, _ other: CGFloat) -> CGFloat { one * 0.26 + other / 255 * 0.74 }
            return UIColor(red: mix(red, pale.0), green: mix(green, pale.1), blue: mix(blue, pale.2), alpha: 1)
        })
    }

    var body: some View {
        Canvas { canvas, size in
            let picture = EvidenceThreads(evidence, width: size.width, height: size.height, seed: seed)
            for (index, thread) in picture.threads().enumerated() {
                var path = Path()
                path.addLines(thread.map { CGPoint(x: $0.x, y: $0.y) })
                var lines = canvas
                // Quieter than the words around it.
                lines.opacity = picture.strength(of: index) / 2
                lines.stroke(path, with: .foreground, lineWidth: 1)
            }
            for knot in picture.knots {
                let circle = Path(ellipseIn: CGRect(x: knot.x - 5.5, y: knot.y - 5.5, width: 11, height: 11))
                if knot.supports { canvas.fill(circle, with: .foreground) } else {
                    // Open, so the threads do not run through it.
                    var hole = canvas
                    hole.blendMode = .destinationOut
                    hole.fill(circle, with: .color(.black))
                    canvas.stroke(circle, with: .foreground, lineWidth: 2.2)
                }
            }
        }
        // The hole goes through the threads only, not through what lies below them.
        .compositingGroup()
        .foregroundStyle(Self.colour)
        .accessibilityHidden(true).allowsHitTesting(false)
    }
}

/// Why there is no research to show, and what is then said. The one place that knows it, for when research comes to live on the phone.
enum NoResearchData {
    case notConnected
    /// A service is connected, and it has no research for a phone.
    case notSupported

    /// Nil where there is research.
    @MainActor static func now(_ session: MobileSession) -> NoResearchData? {
        // The phone keeps its own projects, so this is only for a screen without its library.
        session.research != nil ? nil : session.connection == nil ? .notConnected : .notSupported
    }

    /// Where research would stand.
    var words: String { self == .notConnected ? "连接 Spark 服务后可以使用" : "当前服务还不支持研究项目" }
}

extension ResearchWords {
    /// What stands at the right above the judgement: that it is due, else what is new, else its day.
    static func state(of lead: ResearchLead, due: Int) -> String {
        if lead.isDue { return due > 1 ? "今天复核1/\(due)" : "今天复核" }
        if lead.fresh > 0 { return "新增\(lead.fresh)条证据" }
        return lead.day.isEmpty ? "" : researchDay(lead.day) + "复核"
    }

    /// Nil until the project was read.
    static func counts(of lead: ResearchLead) -> String? {
        guard let supports = lead.supports, let opposes = lead.opposes else { return nil }
        let words = [supports > 0 ? "支持\(supports)" : nil, opposes > 0 ? "反驳\(opposes)" : nil].compactMap(\.self)
        return words.isEmpty ? "暂无证据" : words.joined(separator: "，")
    }
}

/// The projects that changed last, and the way to all of them.
struct ResearchFront: View {
    let research: Research
    @Environment(Place.self) private var place
    @State private var adding = false

    var body: some View {
        Group {
            if let problem = research.frontProblem { Note(text: problem, action: ("重试", { Task { await research.load(); await research.loadFront() } })).plainRow() }
            RecentCard(title: "最近的研究", add: ("新建研究项目", { adding = true })) {
                let recent = research.recent
                ForEach(recent) { one in
                    RecentRow { place.study(.project(one.id)) } words: { ProjectLines(recent: one) }
                }
                if recent.isEmpty { RecentNone(words: "还没有研究项目") }
                if let count = research.projects?.count, count > 0 { AllRow(title: "全部研究项目", count: count) { place.study() } }
            }
        }
        .task(id: research.frontStamp) { await research.loadFront() }
        .sheet(isPresented: $adding) { NewProjectForm(research: research) { place.study(.project($0)) } }
    }
}

struct ProjectLines: View {
    let recent: ResearchRecent
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
            layout {
                Text(simplified: recent.project.name).lettered(.tag).fontWeight(.semibold).foregroundStyle(Color.tone(.ink)).lineLimit(textSize.isAccessibilitySize ? 3 : 1)
                if !textSize.isAccessibilitySize { Spacer(minLength: 0) }
                state
            }
            Text(simplified: line).lettered(.preview).foregroundStyle(Color.tone(.muted)).lineLimit(textSize.isAccessibilitySize ? 3 : 1)
        }
    }

    private var line: String {
        if let statement = recent.statement { return statement }
        guard let judgements = recent.judgements, let evidence = recent.evidence else { return recent.project.topic }
        return judgements == 0 ? "还没有判断" : "\(judgements)个判断，\(evidence)条证据"
    }

    @ViewBuilder private var state: some View {
        let words: (String, Bool)? = switch recent.state {
        case .due: ("今天复核", true)
        case .fresh(let count): ("新增\(count)条证据", true)
        case .day(let day): (researchDay(day) + "复核", false)
        case .none: nil
        }
        if let (text, isNew) = words {
            Text(text).lettered(.tally).fontWeight(isNew ? .semibold : nil).foregroundStyle(Color.tone(isNew ? .accent : .muted)).monospacedDigit().lineLimit(1).fixedSize()
        }
    }
}
