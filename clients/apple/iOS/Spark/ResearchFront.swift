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

    /// As the first row of the page.
    static func row(_ research: Research, asks: Bool, articles: Int?, @ViewBuilder buttons: () -> some View) -> some View {
        BlueTop("复盘", buttons: buttons, lines: { EmptyView() }) {
            ResearchTop(research: research)
        } bar: {
            // Without a model to ask its place stays empty, so that the top is the same.
            if asks { ResearchAsk(articles: articles) } else { Color.clear.frame(height: BlueTopMeasure.barHeight).accessibilityHidden(true) }
        }
    }

    var body: some View {
        Group {
            if let lead = research.lead { judgement(lead) } else if research.projects?.isEmpty == true || research.hasNoJudgement { start } else {
                // On its way, or it could not be read, which the list below says.
                EvidencePicture(evidence: [], seed: 4).padding(.horizontal, -21)
                    .overlay { if research.frontProblem == nil { ProgressView("正在读取…").tint(Color.onBlue) } }
            }
        }
        .foregroundStyle(Color.onBlue).buttonStyle(.plain)
        .sheet(isPresented: $adding) { NewProjectForm(research: research) { place.study(.project($0)) } }
        .sheet(item: $reviewing) { ReviewForm(file: $0.file, thesis: $0.thesis) }
    }

    private var start: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("写下一个判断，\n用读过的文章检验它").lettered(.judgement).lineLimit(3).minimumScaleFactor(0.6)
                .accessibilityAddTraits(.isHeader).layoutPriority(1).padding(.top, 4)
            Spacer(minLength: 0)
            HStack {
                Spacer(minLength: 0)
                Button { adding = true } label: { Label("新建研究项目", systemImage: "plus").labelStyle(PillLabel()) }.buttonStyle(OnBlueButton())
            }
        }
        .padding(.top, isPhone ? 12 : 0).padding(.bottom, 4)
        // From the edge to the edge of the top.
        .background { RisingLines().padding(.horizontal, isPhone ? -21 : -22).padding(.top, isPhone ? 6 : -6) }
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }

    private func judgement(_ lead: ResearchLead) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { place.study(.judgement(project: lead.project.id, id: lead.thesis)) } label: {
                VStack(alignment: .leading, spacing: 0) {
                    heading(lead)
                    Text(simplified: lead.statement).lettered(.judgement).lineLimit(2).minimumScaleFactor(0.7).multilineTextAlignment(.leading).padding(.top, 4).layoutPriority(1)
                    EvidencePicture(evidence: lead.evidence).frame(minHeight: 0, maxHeight: 14).padding(.horizontal, -21).padding(.top, 6)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).contentShape(.rect)
                .accessibilityElement(children: .combine).accessibilityHint("打开判断")
            }
            // Where very large letters leave no room beside the button, the counts go above it.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 18) {
                    counts(lead)
                    Spacer(minLength: 0)
                    if lead.isDue { reviewButton(lead) } else { day(lead) }
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 18) { counts(lead) }
                    if lead.isDue { reviewButton(lead) } else { day(lead) }
                }
            }
            .lineLimit(1).minimumScaleFactor(0.7).frame(minHeight: 36)
        }
        .padding(.top, isPhone ? 12 : 0).padding(.bottom, 4)
        // The height of the top follows the letters only so far.
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }

    /// The project and what is new. Its kind is left out where there is no room for all of it.
    private func heading(_ lead: ResearchLead) -> some View {
        let name = Text(simplified: lead.project.name).font(.body.weight(.semibold))
        let news = Text("新增 \(lead.fresh) 条证据").font(.footnote.weight(.semibold)).monospacedDigit()
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                name.fixedSize()
                Text(simplified: lead.project.topic).font(.footnote).foregroundStyle(Color.onBlueFaint).fixedSize()
                Spacer(minLength: 0)
                if lead.fresh > 0 { news.fixedSize() }
            }
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                name
                Spacer(minLength: 0)
                if lead.fresh > 0, !size.isAccessibilitySize { news.fixedSize() }
            }
        }
        .lineLimit(1)
    }

    private func reviewButton(_ lead: ResearchLead) -> some View {
        Button(research.dueCount > 1 ? "今天复核 \(research.dueCount)" : "今天复核") { review(lead) }.buttonStyle(OnBlueButton()).fixedSize()
    }

    @ViewBuilder private func day(_ lead: ResearchLead) -> some View {
        if !lead.day.isEmpty { Text(researchDay(lead.day) + "复核").font(.subheadline).monospacedDigit().foregroundStyle(Color.onBlueFaint) }
    }

    /// Nothing before the project was read, so no wrong number shows for a moment.
    @ViewBuilder private func counts(_ lead: ResearchLead) -> some View {
        if let supports = lead.supports, let opposes = lead.opposes {
            HStack(spacing: 7) { Circle().frame(width: 9, height: 9).accessibilityHidden(true); Text("支持 \(supports)") }.font(.subheadline).accessibilityElement(children: .combine)
            if opposes > 0 {
                HStack(spacing: 7) { Circle().strokeBorder(lineWidth: 2).frame(width: 10, height: 10).accessibilityHidden(true); Text("反驳 \(opposes)") }.font(.subheadline).accessibilityElement(children: .combine)
            }
        }
    }

    /// The form at once, when the judgement is here and the person may review it. Its page says otherwise why not.
    private func review(_ lead: ResearchLead) {
        let file = research.file(lead.project.id)
        if let one = file.contents?.record("thesis", lead.thesis), file.mayReview(one) { reviewing = Reviewing(file: file, thesis: one) } else { place.study(.judgement(project: lead.project.id, id: lead.thesis)) }
    }
}

/// The one thing to do on the blue: a small pill, white there, the accent in the dark. It is pressed 44 high.
private struct OnBlueButton: ButtonStyle {
    @Environment(\.colorScheme) private var scheme

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.subheadline.weight(.semibold)).padding(.horizontal, 24).frame(minHeight: 36)
            .foregroundStyle(Color.tone(scheme == .dark ? .paper : .accent)).background(scheme == .dark ? Color.tone(.accent) : .white, in: Capsule())
            .contentShape(Capsule().inset(by: -4)).opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// The icon close before the words.
private struct PillLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) { configuration.icon; configuration.title }
    }
}

/// Thin pale lines that rise from the lower left to the upper right, where there is no judgement yet.
private struct RisingLines: View {
    var body: some View {
        Canvas { canvas, size in
            let sx = size.width / 390, sy = size.height / 150
            for index in 0..<24 {
                let t = Double(index) / 23, w = sin(Double(index) * 2.4)
                func point(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x * sx, y: y * sy) }
                var path = Path()
                path.move(to: point(-12, 92 + t * 56))
                path.addCurve(to: point(402, 70 - t * 84), control1: point(104 + w * 34, 182 - t * 96), control2: point(236 - w * 40, -4 + t * 132))
                var line = canvas
                line.opacity = 0.16 + 0.34 * abs(sin(Double(index) * 0.7))
                line.stroke(path, with: .color(Color(red: 0xA9 / 255, green: 0xC4 / 255, blue: 0xF5 / 255)), lineWidth: 1)
            }
        }
        .accessibilityHidden(true).allowsHitTesting(false)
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
                Text(articles.map { "向 \($0.words) 篇资料提问" } ?? "提问").lettered(.field).foregroundStyle(Color.tone(.muted)).lineLimit(1).minimumScaleFactor(0.5)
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

/// The research of 「复盘」 below its top: the title with the way to a new project, and up to three projects.
struct ResearchFront: View {
    let research: Research
    @Environment(Place.self) private var place
    @Environment(\.dynamicTypeSize) private var size
    @State private var adding = false

    var body: some View {
        let count = research.projects?.count ?? 0, outlines = research.outlines
        // Very large letters take a line for the title and one for the buttons.
        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 4))
        Section {
            if research.projects?.isEmpty != true {
                layout {
                    Text("研究项目").lettered(.section).foregroundStyle(Color.tone(.ink)).accessibilityAddTraits(.isHeader)
                    if !size.isAccessibilitySize { Spacer(minLength: 0) }
                    HStack(spacing: 4) {
                        if count > 0 {
                            Button("全部 \(count)") { place.study() }.font(.subheadline.weight(.semibold)).foregroundStyle(Color.tone(.accent)).buttonStyle(.plain)
                                .padding(.horizontal, 12).frame(minHeight: 44).contentShape(.rect)
                        }
                        // Where the top offers a new project, it is not offered twice.
                        if !(research.lead == nil && research.hasNoJudgement) {
                            Button { adding = true } label: {
                                Label("新建", systemImage: "plus").labelStyle(.titleAndIcon).font(.subheadline.weight(.semibold)).foregroundStyle(Color.tone(.accent))
                                    .padding(.leading, 11).padding(.trailing, 15).frame(minHeight: 40).background(Color.tone(.side), in: Capsule()).frame(minHeight: 44).contentShape(.rect)
                            }
                            .buttonStyle(.plain).accessibilityLabel("新建研究项目")
                        }
                    }
                    .lineLimit(1).minimumScaleFactor(0.6)
                }
                .plainRow()
            }
            if let problem = research.frontProblem { Note(text: problem, action: ("重试", { Task { await research.load(); await research.loadFront() } })).plainRow() }
            ForEach(outlines) { one in
                Button { place.study(.project(one.id)) } label: { OutlineRow(outline: one) }
                    .buttonStyle(.plain).linedRow(top: 9, bottom: 9, isLast: one.id == outlines.last?.id)
            }
        }
        .task(id: research.frontStamp) { await research.loadFront() }
        .sheet(isPresented: $adding) { NewProjectForm(research: research) { place.study(.project($0)) } }
    }
}

/// The day of the next review, the name of a project, and one of its judgements.
private struct OutlineRow: View {
    let outline: ResearchOutline
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 0))
        layout {
            day.frame(minWidth: 50, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) { name.lineLimit(1).fixedSize(); Spacer(minLength: 0); state }
                    HStack(alignment: .firstTextBaseline, spacing: 10) { name.lineLimit(textSize.isAccessibilitySize ? 3 : 1); Spacer(minLength: 0); if !textSize.isAccessibilitySize { state.fixedSize() } }
                }
                if textSize.isAccessibilitySize { state }
                if let next = outline.next { Text(simplified: next.text("statement")).font(.subheadline).foregroundStyle(Color.tone(.ink)).lineLimit(textSize.isAccessibilitySize ? 3 : 1) }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading).contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    private var name: Text { Text(simplified: outline.project.name).font(.body.weight(.semibold)).foregroundStyle(Color.tone(.ink)) }

    private var state: some View {
        let isNew = outline.fresh > 0
        // Before the project was read there is only what the list says of it.
        let words = isNew ? "新增 \(outline.fresh) 条证据" : outline.judgements.map { $0 == 0 ? "暂无判断" : "\($0) 个判断" } ?? outline.project.topic
        return Text(simplified: words).lettered(.meta).fontWeight(isNew ? .semibold : nil).foregroundStyle(Color.tone(isNew ? .accent : .muted)).monospacedDigit().lineLimit(1)
    }

    @ViewBuilder private var day: some View {
        let parts = outline.day.split(separator: "-").compactMap { Int($0) }
        if outline.isDue {
            Text(textSize.isAccessibilitySize ? "今天复核" : "今天\n复核").font(.caption.weight(.semibold)).foregroundStyle(Color.tone(.accent))
        } else if parts.count == 3 {
            if textSize.isAccessibilitySize { Text("\(parts[1]) 月 \(parts[2]) 日复核").font(.caption).foregroundStyle(Color.tone(.muted)) } else {
                VStack(alignment: .leading, spacing: 0) {
                    Text("\(parts[1]) 月").font(.caption)
                    Text("\(parts[2])").font(.title2.weight(.semibold)).monospacedDigit().foregroundStyle(Color.tone(.ink))
                    Text("复核").font(.caption)
                }
                .foregroundStyle(Color.tone(.muted))
                // Heard as one day.
                .accessibilityElement(children: .ignore).accessibilityLabel("\(parts[1]) 月 \(parts[2]) 日复核")
            }
        } else { Color.clear.frame(width: 0, height: 0).accessibilityHidden(true) }
    }
}
