import SparkCore
import SparkMobile
import SwiftUI

/// A research citation stays in the change stack. Reading or annotating the
/// complete document revalidates the same anchor and opens the regular reader.
struct MorningPassage: View {
    let connection: Connection
    let report: ResearchArchive
    let desk: MorningDesk
    let citation: MorningCitation
    @Environment(MobileSession.self) private var session
    @Environment(Place.self) private var place
    @Environment(SparkChrome.self) private var chrome
    @State private var source: Episodes.StudySource?
    @State private var opening = false

    private var page: ReaderPage {
        connection.page(kind: .doc, id: citation.target.id, title: citation.title, updated: citation.updated)
    }

    private var role: String {
        if report.backgroundSource == citation.index { return "背景材料" }
        if report.groupedSources.contains(where: { $0.contains(citation.index) }) { return "同组观测" }
        return "引用依据"
    }

    private var highlighted: AttributedString {
        var value = AttributedString(SparkText.nfc(citation.target.quote))
        if let range = value.range(of: citation.quote) {
            value[range].backgroundColor = Color.sparkPair(0xF7E5BD, 0x574429)
        }
        return value
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                StudyLabel(text: source?.category ?? page.item.category ?? "原文")
                let name = source?.source ?? page.item.source ?? ""
                let date = Date(timeIntervalSince1970: Double(citation.updated)).dayWords
                Text(verbatim: name.isEmpty ? date : name + " · " + date)
                    .font(.footnote).foregroundStyle(Color.tone(.muted))
            }
            StudyTitle(text: citation.title)
            controls
            let lead = citation.previous.reduce(0) { $0 + $1.count } > 130
                ? Array(citation.previous.suffix(1)) : citation.previous
            ForEach(lead.indices, id: \.self) { i in
                paragraph(lead[i]).lineLimit(4)
            }
            Text(highlighted).passageFace(18).lineSpacing(11).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Text(role).font(.footnote.weight(.semibold)).foregroundStyle(Color.tone(.muted))
                Spacer()
                Button("复核判断 →") {
                    place.review = .study(StudyDesk(archive: report.id, section: .overview, detail: .decisions))
                    place.tab = .review
                }.buttonStyle(RoomyButton())
            }.overlay(alignment: .bottom) { Rule() }
            ForEach(citation.next.indices, id: \.self) { i in
                paragraph(citation.next[i])
            }
            Button("在全文中定位 →") { open(notes: false) }.buttonStyle(RoomyButton()).disabled(opening)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: citation.target.id) {
            guard let episodes = session.episodes, session.current === connection,
                  page.item.source == nil || page.item.category == nil else { return }
            let sources = try? await episodes.studySources()
            guard !Task.isCancelled, session.current === connection, desk.passage?.target == citation.target else { return }
            source = sources?.first { $0.id == citation.target.id && $0.revision == citation.target.rev && $0.title == citation.title }
        }
    }

    private var controls: some View {
        HStack(spacing: 16) {
            if connection.hasLists {
                let starred = page.state.starred == true
                Button { page.set(.starred, !starred) } label: {
                    Label("星标", systemImage: starred ? "star.fill" : "star")
                        .foregroundStyle(starred ? Color.sparkStar : Color.tone(.muted))
                }
            }
            Button("批注") { open(notes: true) }
            Button {
                if chrome.panelOpen { chrome.closePanel() } else { chrome.openPanel() }
            } label: {
                HStack(spacing: 5) { Text("关联"); Image(systemName: "sidebar.right") }
            }.foregroundStyle(Color.tone(.accent))
            Spacer(minLength: 0)
            Button("全文") { open(notes: false) }
        }
        .buttonStyle(.plain).font(.subheadline).foregroundStyle(Color.tone(.muted))
        .frame(minHeight: 48).overlay(alignment: .bottom) { Rule() }.disabled(opening)
    }

    @ViewBuilder private func paragraph(_ text: String) -> some View {
        if text.hasPrefix("#") {
            Text(verbatim: String(text.drop(while: { $0 == "#" || $0.isWhitespace })))
                .font(.body.weight(.semibold)).accessibilityAddTraits(.isHeader)
        } else {
            Text(verbatim: ArticleText.plain(text)).passageFace(18).lineSpacing(11)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func open(notes: Bool) {
        opening = true
        Task {
            defer { opening = false }
            await desk.locate(citation.index, report: report, connection: connection, session: session,
                              place: place, full: true, notes: notes)
        }
    }
}
