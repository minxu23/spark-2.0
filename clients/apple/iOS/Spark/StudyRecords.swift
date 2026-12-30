import SparkCore
import SparkMobile
import SwiftUI

struct StudyOverview: View {
    let archive: ResearchArchive
    let desk: StudyDesk
    @StudyLanguage private var t

    var body: some View {
        let pending = archive.studyPending
        VStack(alignment: .leading, spacing: 14) {
            StudyQuote(label: pending.isEmpty ? t.status(archive.versions?.current?.status) : t("待复核判断", "Claim to review"),
                       text: archive.studyLead.isEmpty ? archive.question : archive.studyLead, tone: pending.isEmpty ? .signal : .warm)
            StudyActions {
                if !archive.claims.isEmpty {
                    Button(t("复核判断", "Review claims")) { desk.detail = .decisions }.buttonStyle(StudyAction())
                }
                Button(t("历史版本", "History")) { desk.detail = .history }.buttonStyle(RoomyButton())
            }
            StudyHeading(text: t("研究进展", "Research progress"))
            VStack(alignment: .leading, spacing: 0) {
                StudyLine(label: archive.created.formatted(date: .abbreviated, time: .shortened),
                          title: t.status(archive.versions?.current?.status),
                          detail: t("\(archive.claims.count) 项判断 · \(pending.count) 项待复核", "\(archive.claims.count) claims · \(pending.count) to review")) {
                    desk.show(.report)
                }
                StudyLine(label: t("研究材料", "Sources"), title: t("核对原段", "Check passages"),
                          detail: t("本版使用 \(archive.excerpts?.count ?? 0) 份资料", "\(archive.excerpts?.count ?? 0) sources used")) {
                    desk.show(.materials)
                }
            }
            if let pending = archive.versions?.current?.pending, !pending.isEmpty {
                StudyHeading(text: t("未决问题", "Open questions"))
                ForEach(pending.indices, id: \.self) { i in Text(verbatim: pending[i]).textSelection(.enabled) }
            }
            FormWords(t("移动端暂不支持安排复核或自动跟踪。", "Scheduling reviews and automatic tracking are unavailable on mobile."))
                .font(.footnote)
        }
    }
}

struct StudyReport: View {
    let episodes: Episodes
    @Bindable var desk: StudyDesk
    let archive: ResearchArchive
    private var page: ResearchDialogue.Page { desk.reportPage }
    @StudyLanguage private var t

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(ResearchDialogue.Page.allCases, id: \.self) { item in
                        Button(title(item)) { desk.reportPage = item }
                            .buttonStyle(StudyAction(selected: item == page, primary: false))
                            .accessibilityAddTraits(item == page ? .isSelected : [])
                    }
                }
            }
            StudyLabel(text: t.status(archive.versions?.current?.status))
            if let time = archive.trace?.milestones { StudyMilestones(timing:time) }
            if let versions = archive.versions {
                StudyChanges(changes:versions.changes,expanded:$desk.showingChanges) { n in
                    guard let window = archive.trace?.windows.first(where:{ $0.id == n }),
                          let excerpts = archive.excerpts, let graph = archive.evidence,
                          window.source > 0, window.source <= excerpts.count, window.source <= graph.sources.count,
                          !graph.sources[window.source-1].restricted else { return nil }
                    let document = excerpts[window.source-1]
                    guard let quote = window.quote(document.paragraphs) else { return nil }
                    return (document.title,StudyPassage(episodes:episodes,desk:desk,archive:archive,index:window.source-1,text:quote))
                }
            }
            let heading = archive.markdown.components(separatedBy: "\n").first ?? ""
            if heading.hasPrefix("# ") {
                Text(verbatim: String(heading.dropFirst(2))).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
            }
            let paragraphs = page.text(in: archive.markdown).split(separator: "\n").map(String.init)
            if paragraphs.isEmpty {
                FormWords(t("此版没有单列该部分，请切换到全文。", "This edition has no separate section here. Switch to Full text."))
            }
            ForEach(paragraphs.indices, id: \.self) { n in
                let paragraph = paragraphs[n]
                if paragraph.hasPrefix("### ") || paragraph.hasPrefix("## ") {
                    StudyHeading(text: String(paragraph.drop(while: { $0 == "#" || $0.isWhitespace })))
                } else if paragraph != heading || !heading.hasPrefix("# ") {
                    StudyParagraph(episodes: episodes, desk: desk, archive: archive, paragraph: paragraph)
                }
            }
            .id(page)
            Button(t("查看历史版本", "Version history")) { desk.detail = .history }.buttonStyle(RoomyButton())
        }
    }

    private func title(_ item: ResearchDialogue.Page) -> String {
        switch item {
        case .summary: t(item.rawValue, "Summary")
        case .insights: t(item.rawValue, "Insights")
        case .body: t(item.rawValue, "Full text")
        }
    }
}

struct StudyRecord: View {
    let episodes: Episodes
    @Bindable var desk: StudyDesk
    let detail: StudyDesk.Detail
    @Environment(\.isPhone) private var isPhone
    private var margin: CGFloat { isPhone ? 20 : 32 }
    @Environment(\.scenePhase) private var phase
    @Environment(MobileSession.self) private var session
    @StudyLanguage private var t
    @State private var verified = false
    @State private var showAll = false
    @State private var version: Int?
    @State private var claimID: String?

    private var available: Bool { phase == .active && session.current?.isLocal == true && session.episodes === episodes }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if available, verified, let archive = desk.archive {
                    StudyTitle(text: archive.studyTitle)
                    if detail == .history { history(archive) } else { decisions(archive) }
                } else if desk.archive == nil {
                    FormWords(t("原段或档案已不可用，请返回主题重新查证。", "Sources or archive unavailable. Return to the topic and recheck."))
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: 730, alignment: .leading)
            .padding(.horizontal, margin).padding(.vertical, 16).frame(maxWidth: .infinity)
        }
        .foregroundStyle(Color.tone(.ink)).background(Color.tone(.paper).ignoresSafeArea())
        .navigationTitle(detail == .history ? t("历史版本", "History") : t("复核判断", "Review claims"))
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $desk.detailSource) { ReaderView(page: $0) }
        .task(id: available) { await verify() }
        .onChange(of: desk.archive?.id) { _, id in
            if id == nil { verified = false }
        }
        .onChange(of: session.librarySync?.last) { Task { await verify() } }
    }

    private func verify() async {
        verified = false
        guard available else {
            desk.archive = nil
            return
        }
        if desk.archive == nil, let id = desk.archiveID {
            let records = try? await episodes.researchHistory()
            guard available, !Task.isCancelled, desk.archiveID == id else { return }
            desk.archive = records?.first { $0.id == id }
        }
        guard let archive = desk.archive else { return }
        let readable = await episodes.readableReport(archive)
        guard !Task.isCancelled, available, desk.archive?.id == archive.id else { return }
        if readable { verified = true } else { desk.archive = nil }
    }

    @ViewBuilder private func decisions(_ archive: ResearchArchive) -> some View {
        let pending = archive.studyPending
        let claims = showAll || pending.isEmpty ? archive.claims : pending
        if !pending.isEmpty, pending.count < archive.claims.count {
            Button(showAll ? t("只看待复核", "Pending only") : t("查看全部判断", "All claims")) {
                showAll.toggle()
                claimID = nil
            }.buttonStyle(RoomyButton())
        }
        if let current = claims.first(where: { $0.id == claimID }) ?? claims.first {
            Menu {
                ForEach(claims) { claim in
                    Button(archive.readingLine(claim.text).prose) { claimID = claim.id }
                }
            } label: {
                Label(t("切换判断 · 共 \(claims.count) 项", "Choose claim · \(claims.count)"), systemImage: "list.bullet")
            }.buttonStyle(RoomyButton())
            StudyLabel(text: current.chapter, tone: .muted)
            StudyHeading(text: t("原判断与依据", "Original claim and evidence"))
            StudyParagraph(episodes: episodes, desk: desk, archive: archive, paragraph: current.text).id(current.id)
            if current.citations.isEmpty { FormWords(t("此项没有可定位的原段。", "This claim has no linked passage.")) }
            let issues = archive.versions?.issues.filter { $0.target.id == current.id } ?? []
            ForEach(issues.indices, id: \.self) { index in
                let issue = issues[index]
                StudyQuote(label: t("异议", "Objection"), text: issue.objection, tone: .warm)
                StudyQuote(label: t("处理理由", "Reasoning"), text: issue.decision.reason)
                if !issue.result.isEmpty { Text(verbatim: issue.result).textSelection(.enabled) }
            }
            StudyActions {
                Button(t("全部材料", "All sources")) { desk.show(.materials) }.buttonStyle(StudyAction())
                Button(t("继续查证", "Continue research")) { desk.show(.research) }.buttonStyle(RoomyButton())
            }
        } else {
            FormWords(t("这份报告没有可逐条复核的判断。", "This report has no individual claims to review."))
        }
        FormWords(t("这里可对照原段和已有审查记录。移动端暂不能确认修订、保留判断或暂缓复核。",
                    "Compare sources and existing reviews here. Saving a revision, retaining a claim and deferring review are unavailable on mobile."))
    }

    @ViewBuilder private func history(_ archive: ResearchArchive) -> some View {
        let versions = archive.versions?.versions ?? []
        StudyLabel(text: archive.created.formatted(date: .abbreviated, time: .shortened))
        if versions.isEmpty {
            FormWords(t("本机档案没有单列历史版本。", "This archive has no separate version history."))
            Button(t("查看报告", "Read report")) { desk.show(.report) }.buttonStyle(StudyAction())
        } else {
            FormWords(t("以下是报告生成时保存的各阶段稿件。移动端暂不支持恢复旧版。",
                        "These are the saved stages of report generation. Restoring an older edition is unavailable on mobile."))
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(versions.indices.reversed()), id: \.self) { n in
                    let item = versions[n]
                    StudyLine(label: n == versions.count - 1 ? t("当前稿", "Current") : t("历史稿", "Earlier"),
                              title: t("第 \(n + 1) 稿", "Revision \(n + 1)") + " · " + t.status(item.status),
                              detail: t("\(item.items.count) 项判断", "\(item.items.count) claims"),
                              icon: version == n ? "chevron.down" : "chevron.right") {
                        version = version == n ? nil : n
                    }
                    if version == n {
                        if n > 0 { comparison(item, previous: versions[n - 1]) }
                        Text(verbatim: item.markdown).lineSpacing(6).textSelection(.enabled).padding(.vertical, 14)
                    }
                }
            }
        }
    }

    private func comparison(_ item: ResearchVersions.Version, previous: ResearchVersions.Version) -> some View {
        let before = Dictionary(previous.items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let current = Set(item.items.map(\.id))
        let removed = previous.items.filter { !current.contains($0.id) }
        let changed = item.items.filter { before[$0.id] != $0 }
        return VStack(alignment: .leading, spacing: 12) {
            StudyHeading(text: t("与上一稿对照", "Changes since the previous revision"))
            ForEach(changed.indices, id: \.self) { index in
                let next = changed[index]
                if let prior = before[next.id] { StudyQuote(label: t("修订前", "Before"), text: prior.text, tone: .muted) }
                StudyQuote(label: before[next.id] == nil ? t("新增", "Added") : t("修订后", "After"), text: next.text, tone: .signal)
            }
            ForEach(removed.indices, id: \.self) { index in
                StudyQuote(label: t("撤下", "Removed"), text: removed[index].text, tone: .warm)
            }
            if removed.isEmpty && changed.isEmpty { FormWords(t("判断条目未变化。", "No changes to claims.")) }
        }
    }
}
