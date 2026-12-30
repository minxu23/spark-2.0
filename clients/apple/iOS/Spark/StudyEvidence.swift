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
        .overlay(alignment: .leading) { Color.tone(.rule).frame(width: 3) }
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
    @Environment(MobileSession.self) private var session
    @Environment(\.scenePhase) private var phase
    @StudyLanguage private var t
    @State private var opening = false
    @State private var problem = ""
    @State private var invalid = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if !invalid {
                Text(verbatim: text).passageFace().lineSpacing(6).textSelection(.enabled)
                Button(t("在原文中定位", "Locate in article")) { opening = true }
                    .buttonStyle(RoomyButton()).disabled(opening)
            }
            if !problem.isEmpty { FormWords(problem) }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.tone(.soft), in: RoundedRectangle(cornerRadius: 11))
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
        guard !Task.isCancelled, session.current === connection, phase == .active else { return }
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
    @State private var expanded: Int?
    @State private var checking: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StudyHeading(text: t("研究材料", "Research materials"))
            if let excerpts = archive.excerpts {
                FormWords(t("本版引用 \(excerpts.count) 份资料。新选材只用于下一次研究。", "This report used \(excerpts.count) sources. New selections apply to future research only."))
                ForEach(excerpts.indices, id: \.self) { n in
                    let excerpt = excerpts[n]
                    StudyLine(label: t("材料 \(n + 1)", "Source \(n + 1)"), title: excerpt.title,
                              detail: t("\(excerpt.paragraphs.count) 条摘录", "\(excerpt.paragraphs.count) excerpts"),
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
    @StudyLanguage private var t
    @State private var expanded: Int?
    @State private var checking: Int?

    var body: some View {
        let line = archive.readingLine(paragraph)
        VStack(alignment: .leading, spacing: 6) {
            if !line.prose.isEmpty {
                Text(verbatim: line.prose).lineSpacing(7).textSelection(.enabled)
            }
            ForEach(line.references) { ref in
                if let title = ref.title {
                    Button {
                        if expanded == ref.id { expanded = nil } else { expanded = nil; checking = ref.id }
                    } label: {
                        Label("E\(ref.id) · \(title)", systemImage: expanded == ref.id ? "chevron.down" : "text.quote")
                            .font(.callout).multilineTextAlignment(.leading)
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
