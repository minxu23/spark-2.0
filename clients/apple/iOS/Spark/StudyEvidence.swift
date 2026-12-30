import SparkCore
import SparkMobile
import SwiftUI

struct StudyQuote: View {
    let label: String
    let text: String
    var tone: Tone = .accent

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            StudyLabel(text: label, tone: tone)
            Text(verbatim: text).passageFace().lineSpacing(7).textSelection(.enabled)
        }
        .font(.callout).padding(.leading, 17)
        .overlay(alignment: .leading) { (tone == .signal ? Color.sparkPair(0x007252, 0x5EE2B6) : Color.tone(.rule)).frame(width: 3) }
    }
}

/// A search snippet can be clipped or combine paragraphs. Only navigate when
/// a unique containing paragraph survives in the very same local revision.
struct StudyPassage: View {
    let episodes: Episodes
    let desk: StudyDesk
    var sample: Episodes.ReadingSample? = nil
    var archive: ResearchArchive? = nil
    var index = 0
    let text: String
    var prominent = false
    @Environment(MobileSession.self) private var session
    @Environment(\.scenePhase) private var phase
    @StudyLanguage private var t
    @State private var opening = false
    @State private var problem = ""
    @State private var invalid = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if !invalid {
                Text(verbatim: text).passageFace(prominent ? 21 : 17).lineSpacing(prominent ? 12 : 6).textSelection(.enabled)
                Button(t("在原文中定位", "Locate in article")) { opening = true }
                    .buttonStyle(RoomyButton()).disabled(opening)
            }
            if !problem.isEmpty { FormWords(problem) }
        }
        .padding(prominent ? 0 : 12).frame(maxWidth: .infinity, alignment: .leading)
        .background(prominent ? Color.clear : Color.tone(.soft), in: RoundedRectangle(cornerRadius: 11))
        .task(id: opening) {
            guard opening else { return }
            defer { opening = false }
            await locate()
        }
    }

    private func locate() async {
        guard let connection = session.current, connection.isLocal, session.episodes === episodes, phase == .active else { return }
        let id: String, revision: Int, title: String
        if let sample, await episodes.readableSample(sample) {
            (id, revision, title) = (sample.id, sample.revision, sample.title)
        } else if let archive, let ids = archive.inputs?.ids, let excerpts = archive.excerpts,
                  ids.indices.contains(index), excerpts.indices.contains(index), await episodes.readableReport(archive) {
            (id, revision, title) = (ids[index], excerpts[index].revision, excerpts[index].title)
        } else {
            if !Task.isCancelled { reject() }
            return
        }
        guard !Task.isCancelled, session.current === connection, phase == .active else { return }
        let document = try? await connection.client.reader(kind: .doc, id: id)
        guard !Task.isCancelled, session.current === connection, session.episodes === episodes, phase == .active else { return }
        if let archive {
            guard desk.archive?.id == archive.id, await episodes.readableReport(archive) else { reject(); return }
        } else if let sample, !(await episodes.readableSample(sample)) { reject(); return }
        guard !Task.isCancelled, session.current === connection, session.episodes === episodes, phase == .active else { return }
        guard let document, document.rev == revision, document.title == title else { reject(); return }
        let blocks = SparkText.paragraphs(document.body)
        let quote = SparkText.paragraphs(text).first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let needle = SparkText.nfc(quote)
        let hits = blocks.indices.filter { SparkText.nfc(blocks[$0]).contains(needle) }
        guard !needle.isEmpty, hits.count == 1, let n = hits.first else {
            problem = t("无法唯一定位到原段，请对照上面的摘录。", "No unique paragraph match. Check the excerpt above.")
            return
        }
        let page = connection.page(kind: .doc, id: id, title: title, updated: document.updated)
        page.jump(to: ReviewSource(kind: .doc, id: id, rev: revision, section: .body, paragraph: n, quote: blocks[n]))
        if desk.detail == nil { desk.source = page } else { desk.detailSource = page }
    }

    private func reject() {
        invalid = true
        if let archive, desk.archiveID == archive.id { desk.archive = nil }
        if let sample { desk.invalidSample = sample.id }
        problem = t("资料已变化或不可用，请重新查证。", "The source changed or became unavailable. Search again.")
    }
}

struct StudyMaterials: View {
    let episodes: Episodes
    let desk: StudyDesk
    let archive: ResearchArchive
    @StudyLanguage private var t
    @State private var origins = [String: String]()
    @State private var expanded: Int?
    @State private var checking: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                StudyHeading(text: t("研究材料", "Research materials"))
                Button(t("从书架选材", "Choose sources")) { desk.choosingSources = true }
                    .buttonStyle(RoomyButton()).layoutPriority(1)
            }
            if !archive.claims.isEmpty {
                Button(t("逐条核对", "Check passages")) { desk.detail = .proofs }.buttonStyle(RoomyButton())
            }
            if let excerpts = archive.excerpts {
                FormWords(t("本版引用 \(excerpts.count) 份资料。新选材只用于下一次研究。", "This report used \(excerpts.count) sources. New selections apply to future research only."))
                ForEach(excerpts.indices, id: \.self) { n in
                    let excerpt = excerpts[n]
                    let origin = archive.inputs.flatMap { $0.ids.indices.contains(n) ? origins[$0.ids[n]] : nil }
                    StudyLine(label: origin ?? t("材料 \(n + 1)", "Source \(n + 1)"), title: excerpt.title,
                              detail: excerpt.paragraphs.first ?? "", passageDetail: true,
                              icon: expanded == n ? "chevron.down" : "chevron.right") {
                        if expanded == n { expanded = nil } else { expanded = nil; checking = n }
                    }
                    if expanded == n {
                        ForEach(excerpt.paragraphs.indices, id: \.self) { i in
                            StudyPassage(episodes: episodes, desk: desk, archive: archive, index: n, text: excerpt.paragraphs[i])
                                .padding(.vertical, 6)
                        }
                    }
                }
            }
        }
        .task(id: archive.id) {
            let ids = Set(archive.inputs?.ids ?? [])
            guard let items = try? await episodes.studySources(), !Task.isCancelled,
                  desk.archive?.id == archive.id else { return }
            for item in items where ids.contains(item.id) {
                origins[item.id] = [item.source, item.category].filter { !$0.isEmpty }.joined(separator: " · ")
            }
        }
        .task(id: checking) {
            guard let checking else { return }
            let readable = await episodes.readableReport(archive)
            guard !Task.isCancelled, desk.archive?.id == archive.id else { return }
            self.checking = nil
            if readable { expanded = checking } else { desk.archive = nil }
        }
    }
}

struct StudyParagraph: View {
    let episodes: Episodes
    let desk: StudyDesk
    let archive: ResearchArchive
    let paragraph: String
    var preview = false
    @StudyLanguage private var t
    @State private var expanded: Int?
    @State private var checking: Int?

    var body: some View {
        let line = archive.readingLine(paragraph)
        VStack(alignment: .leading, spacing: 6) {
            if !line.prose.isEmpty {
                Text(verbatim: line.prose).passageFace().lineSpacing(9).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(line.references) { ref in
                if let title = ref.title {
                    Button {
                        if expanded == ref.id { expanded = nil } else { expanded = nil; checking = ref.id }
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Label("E\(ref.id) · \(title)", systemImage: expanded == ref.id ? "chevron.down" : "text.quote")
                                .font(.subheadline.weight(.medium))
                            if preview, expanded != ref.id, let source = archive.excerpt(evidence: ref.id) {
                                Text(verbatim: String(source.drop(while: { $0 != "\n" }).dropFirst()))
                                    .passageFace().lineSpacing(5).lineLimit(3).foregroundStyle(Color.tone(.muted))
                            }
                        }.multilineTextAlignment(.leading)
                    }
                    .buttonStyle(RoomyButton())
                    .accessibilityValue(expanded == ref.id ? t("已展开原段", "Expanded") : t("查看原段", "Show passage"))
                    if expanded == ref.id, let excerpt = archive.excerpt(evidence: ref.id),
                       let anchor = archive.evidence?.anchors.first(where: { $0.evidence == ref.id }) {
                        StudyPassage(episodes: episodes, desk: desk, archive: archive, index: anchor.source - 1,
                                     text: String(excerpt.drop(while: { $0 != "\n" }).dropFirst()))
                    }
                } else {
                    FormWords(t("E\(ref.id) · 原段暂不可用，请重新查证。", "E\(ref.id) · Passage unavailable. Check this source again."))
                }
            }
        }
        .task(id: checking) {
            guard let checking else { return }
            let readable = await episodes.readableReport(archive)
            guard !Task.isCancelled, desk.archive?.id == archive.id else { return }
            self.checking = nil
            if readable { expanded = checking } else { desk.archive = nil }
        }
    }
}

/// Only show an explicit, two-row breakdown with matching totals. Free text
/// and tables without a clear unit remain available in the source report.
struct StudyBreakdown: View {
    let labels: [String]
    let rows: [[String]]
    let amounts: [[Double]]

    init?(_ report: ResearchArchive) {
        guard report.claims.count == 1 else { return nil }
        let lines = report.markdown.components(separatedBy: .newlines)
        let table = lines.indices.filter { lines[$0].hasPrefix("|") }
        guard table.count == 4, table[3] == table[0] + 3 else { return nil }
        let cells = table.map { i in
            lines[i].split(separator: "|", omittingEmptySubsequences: false)
                .dropFirst().dropLast().map { $0.trimmingCharacters(in: .whitespaces) }
        }
        guard cells.allSatisfy({ $0.count == 4 && !$0.contains("") }),
              cells[1].allSatisfy({ $0.contains("---") }),
              cells[0][3].contains("合计") || cells[0][3].contains("总计") else { return nil }
        let numbers = cells.suffix(2).map { $0.dropFirst().compactMap { Double($0) } }
        guard numbers.allSatisfy({ row in
            row.count == 3 && row.allSatisfy { $0.isFinite && $0 > 0 } &&
            abs(row[0] + row[1] - row[2]) <= row[2] * 0.000001
        }) else { return nil }
        labels = cells[0]
        rows = Array(cells.suffix(2))
        amounts = numbers
    }

    var body: some View {
        let colors = [Color.sparkPair(0x2867BA, 0x81B7FF), Color.sparkPair(0xE9C788, 0xCDA460)]
        let peak = max(amounts[0][2], amounts[1][2])
        VStack(spacing: 8) {
            HStack {
                Text(verbatim: labels[3]).fontWeight(.medium)
                Spacer()
                ForEach(0..<2, id: \.self) { n in
                    RoundedRectangle(cornerRadius: 2).fill(colors[n]).frame(width: 8, height: 8)
                    Text(verbatim: labels[n + 1])
                }
            }
            ForEach(rows.indices, id: \.self) { i in
                HStack(spacing: 6) {
                    Text(verbatim: rows[i][0]).frame(width: 44, alignment: .leading)
                    GeometryReader { proxy in
                        HStack(spacing: 2) {
                            ForEach(0..<2, id: \.self) { n in
                                Text(verbatim: rows[i][n + 1]).monospacedDigit().lineLimit(1).minimumScaleFactor(0.65)
                                    .foregroundStyle(n == 0 ? Color.sparkPair(0xFFFFFF, 0x101928) : Color(uiColor: .black))
                                    .frame(width: max(0, proxy.size.width - 2) * CGFloat(amounts[i][n] / peak), height: 24)
                                    .background(colors[n], in: RoundedRectangle(cornerRadius: 4)).clipped()
                            }
                        }
                    }.frame(height: 24)
                    Text(verbatim: rows[i][3]).monospacedDigit().frame(minWidth: 44, alignment: .trailing)
                }.accessibilityElement(children: .combine)
            }
        }.font(.footnote)
    }
}
