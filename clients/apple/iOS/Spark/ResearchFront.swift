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

/// What the blue top of 「复盘」 says: the judgement that most needs a look, with its evidence. It never changes the height of the top.
struct ResearchTop: View {
    let research: Research
    @Environment(Place.self) private var place
    @Environment(\.isPhone) private var isPhone
    @Environment(\.dynamicTypeSize) private var size
    @State private var adding = false
    @State private var reviewing: Reviewing?

    /// Another judgement takes the top as soon as this one is reviewed, so the form keeps its own project.
    private struct Reviewing: Identifiable {
        let file: ResearchFile
        let thesis: InvestmentRecord
        var id: String { file.id + thesis.id }
    }

    /// As the first row of the page. The whole blue is one button to the judgement on it.
    static func row(_ research: Research, asks: Bool, articles: Int?, @ViewBuilder buttons: () -> some View) -> some View {
        ResearchRow(research: research, asks: asks, articles: articles, buttons: buttons())
    }

    var body: some View {
        Group {
            if let lead = research.lead { judgement(lead) } else if research.hasNone { start } else if research.frontProblem == nil {
                // On its way. What could not be read is said below.
                ProgressView("正在读取…").tint(Color.onBlue).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .foregroundStyle(Color.onBlue)
        // The height of the top follows the letters only so far.
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }

    private var start: some View {
        VStack(alignment: .leading, spacing: 6) {
            heading(research.projects?.isEmpty == false ? "还没有判断" : "还没有研究项目", state: "新建", isStrong: true, isDue: false)
            TopInvitation()
        }
        .padding(.top, isPhone ? 12 : 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func judgement(_ lead: ResearchLead) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            heading(lead.project.name, state: ResearchWords.state(of: lead, due: research.dueCount), isStrong: lead.isDue || lead.fresh > 0, isDue: lead.isDue)
            Verdict(statement: lead.statement).padding(.top, 6).layoutPriority(1)
            Spacer(minLength: 0)
            // Nothing before the project was read, so no wrong number shows for a moment.
            if let counts = ResearchWords.counts(of: lead) { Text(counts).lettered(.tally).monospacedDigit().opacity(0.86).lineLimit(1).minimumScaleFactor(0.7) }
        }
        .padding(.top, isPhone ? 12 : 0).padding(.bottom, isPhone ? 10 : 8)
    }

    /// The name at the left, what is to be said of it at the right.
    private func heading(_ name: String, state: String, isStrong: Bool, isDue: Bool) -> some View {
        TopHeading(name: name, state: state, isStrong: isStrong, isDue: isDue)
    }
}

/// The judgement on the blue: two lines of 25, and where it takes more, three of 21 with the rest cut off.
private struct Verdict: View {
    let statement: String
    @ScaledMetric(relativeTo: .title) private var large: CGFloat = 25
    @ScaledMetric(relativeTo: .title3) private var small: CGFloat = 21
    @State private var width: CGFloat = 0

    var body: some View {
        let (isLong, lines) = set
        // A point to spare: the label measures a little differently.
        Text(simplified: lines.isEmpty ? statement : lines.joined(separator: "\n")).lettered(isLong ? .longVerdict : .verdict)
            .lineLimit(max(lines.count, 1)).minimumScaleFactor(0.9).multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .accessibilityLabel(Text(simplified: statement))
    }

    private var set: (isLong: Bool, lines: [String]) {
        func lines(_ size: CGFloat) -> [String] { VerdictLines.balanced(statement, font: UIFont.systemFont(ofSize: size, weight: .bold), width: width - 1) }
        let two = lines(large)
        return two.count <= 2 ? (false, two) : (true, VerdictLines.cut(lines(small), to: 3))
    }
}

/// The first line on the blue of 「复盘」.
private struct TopHeading: View {
    let name, state: String
    var isStrong = false, isDue = false, leads = true
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(simplified: name).lettered(.reflectionName).fontWeight(.semibold).lineLimit(1)
            Spacer(minLength: 0)
            HStack(spacing: 7) {
                if isDue { Circle().fill(Color(red: 1, green: 0x9D / 255, blue: 0x8F / 255)).frame(width: 7, height: 7) }
                Text(state).lettered(.verdictState).fontWeight(isStrong ? .semibold : nil).monospacedDigit().lineLimit(1)
                if leads { Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).opacity(0.8) }
            }
            .opacity(isStrong ? 1 : 0.82).fixedSize(horizontal: !size.isAccessibilitySize, vertical: false)
        }
    }
}

/// What stands where there is nothing to judge yet.
private struct TopInvitation: View {
    var body: some View { Text("写下一个判断，\n用读过的文章检验它").lettered(.verdict).lineLimit(3).minimumScaleFactor(0.6) }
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

    /// At the right of the blue top.
    var state: String { self == .notConnected ? "去连接" : "暂不可用" }
    /// Whether the blue top leads to where a service is connected.
    var leadsToConnect: Bool { self == .notConnected }
    /// Where research would stand.
    var words: String { self == .notConnected ? "连接 Spark 服务后可以使用" : "当前服务还不支持研究项目" }
}

/// The blue of 「复盘」 where there is no research. The same top as with research.
struct NoResearchRow<Buttons: View>: View {
    let lack: NoResearchData
    let asks: Bool
    let connect: () -> Void
    let buttons: Buttons
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isPhone) private var isPhone

    var body: some View {
        BlueTop("复盘", buttons: { buttons }, lines: { EmptyView() }) {
            VStack(alignment: .leading, spacing: 6) {
                TopHeading(name: "研究项目", state: lack.state, isStrong: lack.leadsToConnect, leads: lack.leadsToConnect)
                TopInvitation()
            }
            .padding(.top, isPhone ? 12 : 0)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .foregroundStyle(Color.onBlue).dynamicTypeSize(...DynamicTypeSize.accessibility2)
        } bar: {
            if asks { ResearchAsk(articles: nil) } else { Color.clear.frame(height: BlueTopMeasure.barHeight).accessibilityHidden(true) }
        }
        .opening(BlueTopWhole(name: "研究项目，\(lack.state)，写下一个判断，用读过的文章检验它", hint: "", isOn: lack.leadsToConnect,
                              art: AnyView(Group { if scheme != .dark { Silk() } }), action: connect))
    }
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

private extension Research {
    /// There is no judgement to put on the blue.
    var hasNone: Bool { projects?.isEmpty == true || hasNoJudgement }
}

private struct ResearchRow<Buttons: View>: View {
    let research: Research
    let asks: Bool
    let articles: Int?
    let buttons: Buttons
    @Environment(Place.self) private var place
    @Environment(\.colorScheme) private var scheme
    @State private var adding = false

    var body: some View {
        BlueTop("复盘", buttons: { buttons }, lines: { EmptyView() }) {
            ResearchTop(research: research)
        } bar: {
            // Without a model to ask its place stays empty, so that the top is the same.
            if asks { ResearchAsk(articles: articles) } else { Color.clear.frame(height: BlueTopMeasure.barHeight).accessibilityHidden(true) }
        }
        .opening(whole)
        .sheet(isPresented: $adding) { NewProjectForm(research: research) { place.study(.project($0)) } }
    }

    private var whole: BlueTopWhole {
        // In the dark there is only the colour.
        let art = AnyView(Group { if scheme != .dark { Silk() } })
        if let lead = research.lead {
            let words = [lead.project.name, ResearchWords.state(of: lead, due: research.dueCount), lead.statement, ResearchWords.counts(of: lead)]
            return BlueTopWhole(name: words.compactMap(\.self).filter { !$0.isEmpty }.joined(separator: "，"), hint: "打开判断", art: art) {
                place.study(.judgement(project: lead.project.id, id: lead.thesis))
            }
        }
        let none = research.hasNone
        return BlueTopWhole(name: none ? "新建研究项目，写下一个判断，用读过的文章检验它" : "正在读取研究项目", hint: "", isOn: none, art: art) { adding = true }
    }
}

/// Fine pale threads of one bundle, from the lower left to the upper right. Quiet where the words stand.
private struct Silk: View {
    var body: some View {
        Canvas { canvas, size in
            let width = size.width, height = size.height, rise = atan2(height * 0.62, width), length = hypot(width, height) * 1.12
            for index in 0..<46 {
                let u = Double(index) / 45 * 2 - 1
                var path = Path()
                for step in 0...64 {
                    let t = Double(step) / 64, angle = rise + 0.16 * sin(t * 3.1)
                    let wide = (9 + height * 0.62 * pow(t, 1.35)) * (u + 0.34 * sin(t * 5.4 + u * 2.6))
                    let point = CGPoint(x: -26 + cos(angle) * length * t - sin(angle) * wide, y: height + 14 - sin(angle) * length * t - cos(angle) * wide)
                    if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
                }
                var line = canvas
                line.opacity = 0.2 + 0.46 * abs(sin(Double(index) * 0.33 + 0.4))
                line.stroke(path, with: .color(Color(red: 0xA9 / 255, green: 0xC4 / 255, blue: 0xF5 / 255)), lineWidth: 1)
            }
        }
        .mask {
            Canvas { canvas, size in
                // The phone's top is 340 high, a card 244.
                let isPhone = size.height > 290 && size.width < 450
                let centre = isPhone ? CGPoint(x: 130, y: 165) : CGPoint(x: min(230, size.width * 0.4), y: 62)
                let radius = isPhone ? 200 : min(330, size.width * 0.62)
                var oval = canvas
                oval.translateBy(x: centre.x, y: centre.y)
                oval.scaleBy(x: 1, y: 0.6)
                let gradient = Gradient(stops: [.init(color: .black.opacity(0.23), location: 0), .init(color: .black.opacity(0.29), location: 0.6), .init(color: .black, location: 1)])
                oval.fill(Path(CGRect(x: -2000, y: -2000, width: 4000, height: 4000)), with: .radialGradient(gradient, center: .zero, startRadius: 0, endRadius: radius))
            }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// Looks like a field on the blue, and opens the page where the question is written.
struct ResearchAsk: View {
    let articles: Int?
    @Environment(Place.self) private var place
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button { place.review = .discussion } label: {
            HStack(spacing: 11) {
                Image(systemName: "bubble.left").font(.system(size: 17)).foregroundStyle(Color.tone(.accent)).accessibilityHidden(true)
                Text(articles.map { "向\($0.words)篇资料提问" } ?? "提问").lettered(.field).foregroundStyle(Color.tone(.muted)).lineLimit(1).minimumScaleFactor(0.5)
                Spacer(minLength: 0)
                Image(systemName: "arrow.up").font(.system(size: 16, weight: .semibold)).foregroundStyle(Color.tone(scheme == .dark ? .paper : .soft))
                    .frame(width: 38, height: 38).background(Color.tone(.accent), in: Circle()).accessibilityHidden(true)
            }
            .padding(.leading, 17).padding(.trailing, 7).frame(maxWidth: .infinity, minHeight: BlueTopMeasure.barHeight)
            .background(Color.blueField, in: Capsule()).contentShape(.rect)
        }
        .buttonStyle(.plain).dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .accessibilityElement(children: .combine).accessibilityHint("回答注明出处")
    }
}

/// Below the blue: the projects that changed last, and the way to all of them.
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

private struct ProjectLines: View {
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
