import SparkCore
import SparkMobile
import SwiftUI

/// The evidence of a judgement as a bundle of threads. The numbers beside it say the same, so nobody has to see it.
struct EvidencePicture: View {
    let evidence: [Bool]
    var spread = 33.0
    var seed = 2.0

    var body: some View {
        Canvas { canvas, size in
            let picture = EvidenceThreads(evidence, width: size.width, height: size.height, spread: spread, seed: seed)
            for (index, thread) in picture.threads().enumerated() {
                var path = Path()
                path.addLines(thread.map { CGPoint(x: $0.x, y: $0.y) })
                var lines = canvas
                lines.opacity = picture.strength(of: index)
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
        .accessibilityHidden(true).allowsHitTesting(false)
    }
}

/// What the blue top of 「复盘」 says: the judgement that most needs a look, with its evidence. It never changes the height of the top.
struct ResearchTop: View {
    let research: Research
    @Environment(Place.self) private var place
    @State private var adding = false
    @State private var reviewing: InvestmentRecord?

    /// As the first row of the page.
    static func row(_ research: Research, @ViewBuilder buttons: () -> some View) -> some View {
        BlueTop("复盘", buttons: buttons, lines: { EmptyView() }) { ResearchTop(research: research) }
    }

    var body: some View {
        Group {
            if let lead = research.lead { judgement(lead) } else if research.projects?.isEmpty == true || research.hasNoJudgement { start } else {
                // On its way, or it could not be read, which the list below says.
                EvidencePicture(evidence: [], spread: 36, seed: 4).padding(.horizontal, -21)
                    .overlay { if research.projects == nil, research.problem == nil { ProgressView("正在读取…").tint(Color.onBlue) } }
            }
        }
        .foregroundStyle(Color.onBlue).buttonStyle(.plain)
        .sheet(isPresented: $adding) { NewProjectForm(research: research) { place.study(.project($0)) } }
        .sheet(item: $reviewing) { one in if let lead = research.lead { ReviewForm(file: research.file(lead.project.id), thesis: one) } }
    }

    private var start: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("写下一个判断，\n用读过的文章检验它").font(.title.weight(.bold)).lineLimit(3).minimumScaleFactor(0.6).padding(.top, 8).accessibilityAddTraits(.isHeader).layoutPriority(1)
            EvidencePicture(evidence: [], spread: 38, seed: 4).frame(minHeight: 30).padding(.horizontal, -21)
            Button { adding = true } label: { Text("新建研究项目").frame(maxWidth: .infinity) }.buttonStyle(OnBlueButton())
        }
    }

    private func judgement(_ lead: ResearchLead) -> some View {
        let more = research.dueCount - 1
        return VStack(alignment: .leading, spacing: 0) {
            Button { place.study(.judgement(project: lead.project.id, id: lead.thesis)) } label: {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .firstTextBaseline, spacing: 9) {
                        Text(simplified: lead.project.name).font(.body.weight(.semibold)).layoutPriority(1)
                        Text(simplified: lead.project.topic).font(.footnote).foregroundStyle(Color.onBlueFaint)
                        Spacer(minLength: 0)
                        if lead.fresh > 0 { Text("新增 \(lead.fresh) 条证据").font(.footnote.weight(.semibold)).monospacedDigit().layoutPriority(2) }
                    }
                    .lineLimit(1)
                    Text(simplified: lead.statement).font(.title.weight(.bold)).lineLimit(2).minimumScaleFactor(0.7).multilineTextAlignment(.leading).padding(.top, 6).layoutPriority(1)
                    EvidencePicture(evidence: lead.evidence, spread: more > 0 ? 20 : 33).frame(minHeight: 30).padding(.horizontal, -21)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).contentShape(.rect)
                .accessibilityElement(children: .combine).accessibilityHint("打开判断")
            }
            HStack(spacing: 18) {
                counts(lead)
                Spacer(minLength: 0)
                if lead.isDue { Button("今天复核") { review(lead) }.buttonStyle(OnBlueButton()) } else if !lead.day.isEmpty {
                    Text(researchDay(lead.day) + "复核").font(.subheadline).monospacedDigit().foregroundStyle(Color.onBlueFaint)
                }
            }
            .lineLimit(1).minimumScaleFactor(0.7).frame(minHeight: 46)
            if lead.isDue, more > 0 {
                Button { place.study() } label: {
                    HStack { Text("另有 \(more) 个判断今天复核").monospacedDigit(); Spacer(minLength: 0); Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).accessibilityHidden(true) }
                        .font(.subheadline).lineLimit(1).frame(minHeight: 44).contentShape(.rect)
                }
                .overlay(alignment: .top) { Color.onBlue.opacity(0.22).frame(height: 1) }
                .padding(.top, 8).padding(.bottom, -10)
            }
        }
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
        if let one = file.contents?.record("thesis", lead.thesis), file.mayReview(one) { reviewing = one } else { place.study(.judgement(project: lead.project.id, id: lead.thesis)) }
    }
}

/// The one thing to do on the blue: white there, the accent in the dark.
private struct OnBlueButton: ButtonStyle {
    @Environment(\.colorScheme) private var scheme

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.callout.weight(.semibold)).padding(.horizontal, 24).frame(minHeight: 46)
            .foregroundStyle(Color.tone(scheme == .dark ? .paper : .accent)).background(scheme == .dark ? Color.tone(.accent) : .white, in: Capsule())
            .contentShape(.capsule).opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// The research of 「复盘」 below its top: the title with the way to a new project, the questions, and up to three projects.
struct ResearchFront: View {
    let research: Research
    /// Whether questions can be asked, and how many articles they go to.
    let asks: Bool
    let articles: Int?
    @Environment(Place.self) private var place
    @State private var adding = false

    var body: some View {
        let count = research.projects?.count ?? 0, outlines = research.outlines
        Section {
            HStack(spacing: 4) {
                Text("研究项目").lettered(.section).foregroundStyle(Color.tone(.ink)).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if count > 0 {
                    Button("全部 \(count)") { place.study() }.font(.subheadline.weight(.semibold)).foregroundStyle(Color.tone(.accent)).buttonStyle(.plain)
                        .padding(.horizontal, 12).frame(minHeight: 44).contentShape(.rect)
                }
                Button { adding = true } label: {
                    Label("新建", systemImage: "plus").labelStyle(.titleAndIcon).font(.subheadline.weight(.semibold)).foregroundStyle(Color.tone(.accent))
                        .padding(.leading, 11).padding(.trailing, 15).frame(minHeight: 40).background(Color.tone(.side), in: Capsule()).frame(minHeight: 44).contentShape(.rect)
                }
                .buttonStyle(.plain).accessibilityLabel("新建研究项目")
            }
            .plainRow()
            if asks { ask.plainRow() }
            if let problem = research.problem { Note(text: problem, action: ("重试", { Task { await research.load() } })).plainRow() }
            ForEach(outlines) { one in
                Button { place.study(.project(one.id)) } label: { OutlineRow(outline: one, isAbove: one.id == research.lead?.project.id) }
                    .buttonStyle(.plain).linedRow(top: 9, bottom: 9, isLast: one.id == outlines.last?.id)
            }
        }
        .task(id: research.frontStamp) { await research.loadFront() }
        .sheet(isPresented: $adding) { NewProjectForm(research: research) { place.study(.project($0)) } }
    }

    /// Looks like a field, and opens the page where the question is written.
    private var ask: some View {
        Button { place.review = .discussion } label: {
            HStack(spacing: 11) {
                Image(systemName: "bubble.left").foregroundStyle(Color.tone(.accent))
                Text(articles.map { "向 \($0.words) 篇资料提问" } ?? "提问").foregroundStyle(Color.tone(.muted)).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Image(systemName: "arrow.up").font(.system(size: 16, weight: .semibold)).foregroundStyle(Color.tone(.paper)).frame(width: 38, height: 38).background(Color.tone(.accent), in: Circle())
            }
            .padding(.leading, 17).padding(.trailing, 6).padding(.vertical, 6).background(Color.tone(.soft), in: RoundedRectangle(cornerRadius: 25)).contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityElement(children: .combine).accessibilityHint("回答注明出处")
    }
}

/// The day of the next review, the name of a project, and one of its judgements.
private struct OutlineRow: View {
    let outline: ResearchOutline
    /// The top of the page says already what is new in it.
    let isAbove: Bool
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
        let isNew = outline.fresh > 0 && !isAbove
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
