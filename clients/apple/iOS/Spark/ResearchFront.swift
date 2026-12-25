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
