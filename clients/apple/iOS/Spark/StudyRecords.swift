import SparkCore
import SparkMobile
import SwiftUI

struct StudyTopicEvidence: View {
    let archive: ResearchArchive
    let reports: [ResearchArchive]
    let episodes: Episodes
    let desk: StudyDesk
    let visit: (UUID) -> Void
    @StudyLanguage private var t
    @State private var expanded = false

    var body: some View {
        DisclosureGroup(t("主题判断与证据关系","Claims and evidence"),isExpanded:$expanded) {
            if expanded {
                if let page = BrainTopicPage(viewing:archive.id,confirmed:nil,readable:reports) {
                    TopicEvidenceView(page,visit:visit,source:{ number in
                        StudyCounterSource(archive:archive,episodes:episodes,desk:desk,number:number)
                    }) { claim in
                        StudyParagraph(episodes:episodes,desk:desk,archive:archive,paragraph:claim.text)
                    }.padding(.vertical,12)
                } else { FormWords(t("本机缺少完整的主题档案或阅读权限。","The topic history is incomplete or inaccessible.")) }
            }
        }
    }
}

/// Uncited counterevidence has a trace window, but no citation anchor.
/// Recheck the live library before revealing the original passage.
private struct StudyCounterSource: View {
    let archive: ResearchArchive
    let episodes: Episodes
    let desk: StudyDesk
    let number: Int
    @StudyLanguage private var t
    @State private var verified = false

    var body: some View {
        Group {
            if !verified {
                ProgressView()
            } else if let w = archive.trace?.windows.first(where:{ $0.id == number }),
                      let rows = archive.excerpts, w.source > 0, w.source <= rows.count,
                      let text = w.quote(rows[w.source-1].paragraphs) {
                Text(verbatim:rows[w.source-1].title).font(.headline)
                StudyPassage(episodes:episodes,desk:desk,archive:archive,index:w.source-1,text:text)
            } else {
                FormWords(t("原段暂不可用，请重新查证。","Passage unavailable. Check this source again."))
            }
        }.task(id:archive.id) {
            let ok = await episodes.readableReport(archive)
            guard !Task.isCancelled, desk.archive?.id == archive.id else { return }
            if ok { verified = true } else { desk.archive = nil }
        }
    }
}

struct StudyOverview: View {
    let archive: ResearchArchive
    let desk: StudyDesk
    @StudyLanguage private var t

    var body: some View {
        let pending = archive.pendingClaims(after: desk.decisions)
        VStack(alignment: .leading, spacing: 14) {
            if let claim = archive.leadClaim(after: desk.decisions) {
                let revisions = desk.revisions(for: claim.id)
                let number = revisions.count + 1
                // Nothing unverified is headlined as a judgement.
                StudyQuote(label: claim.needsReview && revisions.isEmpty ? t("待核假设", "Unverified assumption")
                               : t("当前判断 · 第 \(number) 版", "Current judgment · Version \(number)"),
                           text: revisions.last?.text ?? archive.studyText(claim))
                StudyActions {
                    Button(t("复核新证据", "Review evidence")) { desk.openReview(claim: claim.id) }.buttonStyle(RoomyButton())
                    Button(t("历史版本", "History")) { desk.openReview(.history, claim: claim.id) }.buttonStyle(RoomyButton())
                }.padding(.leading, 17)
            } else {
                StudyQuote(label: t.status(archive.versions?.current),
                           text: archive.studyLead.isEmpty ? archive.question : archive.studyLead)
                Button(t("历史版本", "History")) { desk.detail = .history }.buttonStyle(RoomyButton())
            }
            StudyHeading(text: t("研究进展", "Research progress"))
            VStack(alignment: .leading, spacing: 0) {
                StudyLine(label: archive.created.formatted(date: .abbreviated, time: .shortened),
                          title: t.status(archive.versions?.current),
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
            if let last = desk.decisions.last, last.action != .revise { StudyLabel(text: last.label(t)) }
            StudyTracking(archive: archive, decisions: desk.decisions)
            Button(t("报告生成记录", "Report drafts")) { desk.detail = .history }.buttonStyle(RoomyButton())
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
            if let claim = archive.claims.first, let revision = desk.revisions(for: claim.id).last {
                let number = desk.revisions(for: claim.id).count + 1
                let included = archive.readingLine(ResearchDialogue.Page.summary.text(in: archive.markdown)).prose
                    .split(separator: "\n").contains { $0.trimmingCharacters(in: .whitespaces) == revision.text }
                Button {
                    desk.openReview(.history, claim: claim.id)
                } label: {
                    Text(included ? t("研究报告 · 判断第 \(number) 版", "Report · Judgment v\(number)") :
                            t("本机判断已修订 · 第 \(number) 版", "Local judgment revised · v\(number)"))
                        .font(.footnote.weight(.semibold)).foregroundStyle(Color.sparkGreen)
                }.buttonStyle(.plain)
                if !included {
                    StudyQuote(label: t("本机判断 · 原报告未改写", "Local judgment · Original report preserved"),
                               text: revision.text, tone: .signal)
                }
                if archive.versions != nil { StudyLabel(text: t.status(archive.versions?.current)) }
            } else {
                StudyLabel(text: t("研究报告", "Research report") + " · " + t.status(archive.versions?.current))
            }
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
            let paragraphs = reportBlocks
            if paragraphs.isEmpty {
                FormWords(t("此版没有单列该部分，请切换到全文。", "This edition has no separate section here. Switch to Full text."))
            }
            LazyVStack(alignment: .leading, spacing: 14) {
                ForEach(paragraphs.indices, id: \.self) { n in
                    let paragraph = paragraphs[n]
                    if paragraph.hasPrefix("### ") || paragraph.hasPrefix("## ") {
                        Text(verbatim: String(paragraph.drop(while: { $0 == "#" || $0.isWhitespace })))
                            .font(.body.weight(.semibold)).accessibilityAddTraits(.isHeader).padding(.top, 8)
                    } else if paragraph.hasPrefix("|") {
                        ScrollView(.horizontal) {
                            Text(verbatim: paragraph).font(.system(.footnote, design: .monospaced))
                                .lineSpacing(5).fixedSize().textSelection(.enabled).padding(10)
                        }.background(Color.tone(.soft), in: RoundedRectangle(cornerRadius: 11))
                    } else if paragraph != heading || !heading.hasPrefix("# ") {
                        StudyParagraph(episodes: episodes, desk: desk, archive: archive, paragraph: paragraph,
                                       preview: paragraphs.count <= 12)
                    }
                }
            }.id(page)
            if let claim = archive.leadClaim(after: desk.decisions) {
                Button(t("查看判断记录", "Claim history")) { desk.openReview(.history, claim: claim.id) }.buttonStyle(RoomyButton())
            }
            Button(t("查看历史版本", "Version history")) { desk.detail = .history }.buttonStyle(RoomyButton())
        }
    }

    private var reportBlocks: [String] {
        let lines = page.text(in: archive.markdown).components(separatedBy: .newlines)
        var blocks = [String]()
        var table = [String]()
        for line in lines {
            if line.hasPrefix("|"), line.hasSuffix("|"), !line.contains("[E") {
                table.append(line)
                continue
            }
            if !table.isEmpty { blocks.append(table.joined(separator: "\n")); table.removeAll() }
            if !line.isEmpty { blocks.append(line) }
        }
        if !table.isEmpty { blocks.append(table.joined(separator: "\n")) }
        return blocks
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
    var standalone = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.sparkMargin) private var margin
    @Environment(\.scenePhase) private var phase
    @Environment(MobileSession.self) private var session
    @StudyLanguage private var t
    @State private var verified = false
    @State private var version: Int?

    private var available: Bool { phase == .active && session.current?.isLocal == true && session.episodes === episodes }

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if available, verified, let archive = desk.archive {
                        if detail == .history {
                            StudyTitle(text: archive.studyTitle)
                            history(archive)
                        } else {
                            StudyJudgment(episodes: episodes, desk: desk, archive: archive, proofs: detail == .proofs)
                        }
                    } else if desk.archive == nil {
                        FormWords(t("原段或档案已不可用，请返回主题重新查证。", "Sources or archive unavailable. Return to the topic and recheck."))
                    } else {
                        ProgressView()
                    }
                }
                .id("judgment-top")
                .frame(maxWidth: 730, alignment: .leading)
                .padding(.horizontal, margin).padding(.vertical, 16).frame(maxWidth: .infinity)
            }
            .onChange(of: desk.reviewStep) { reader.scrollTo("judgment-top", anchor: .top) }
        }
        .foregroundStyle(Color.tone(.ink)).background(Color.tone(.paper).ignoresSafeArea())
        .navigationTitle(detail == .history ? t("报告生成记录", "Report drafts") : detail == .proofs ? t("逐条核对", "Check passages") : t("复核判断", "Review claims"))
        .navigationBarTitleDisplayMode(.inline)
        .modifier(InlineHeader(tab: nil, inline: !standalone))
        .safeAreaInset(edge: .top, spacing: 0) {
            if !standalone {
                StudyBar(back: backText, title: detail == .proofs ? t("逐条核对", "Check passages") : t("复核判断", "Review claims"), goBack: goBack) { EmptyView() }
            }
        }
        .navigationDestination(item: $desk.detailSource) { ReaderView(page: $0).systemBar() }
        .task(id: available) { await verify() }
        .onChange(of: desk.archive?.id) { _, id in
            if id == nil { verified = false }
        }
        .onChange(of: session.librarySync?.last) { Task { await verify() } }
    }

    private var backText: String {
        if detail == .proofs { return t("研究材料", "Materials") }
        if detail == .history { return t("研究主题", "Topic") }
        switch desk.reviewStep {
        case .confirm: return t("修订对照", "Compare")
        case .revision, .keep, .later: return t("复核判断", "Review")
        case .previous: return t("历史版本", "History")
        case .restore: return t("历史判断", "Earlier version")
        case .history: return t("复核记录", "Review")
        default: return t("研究主题", "Topic")
        }
    }

    private func goBack() {
        guard detail == .decisions || detail == .judgments else { dismiss(); return }
        switch desk.reviewStep {
        case .confirm: desk.reviewStep = .revision
        case .revision, .keep, .later: desk.reviewStep = .review
        case .previous: desk.reviewStep = .history
        case .restore(let i): desk.reviewStep = .previous(i)
        case .history where detail == .decisions: desk.reviewStep = .review
        default: dismiss()
        }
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
        let entries = readable && detail != .history ? try? await episodes.studyDecisions(archive) : nil
        guard !Task.isCancelled, available, desk.archive?.id == archive.id else { return }
        guard readable, detail == .history || entries != nil else { desk.archive = nil; return }
        if let entries {
            if desk.decisions.last?.id != entries.last?.id, !desk.proposed.isEmpty {
                desk.reviewStep = .review
                desk.proposed = ""; desk.reason = ""
            }
            desk.decisions = entries
        }
        verified = true
    }

    @ViewBuilder private func history(_ archive: ResearchArchive) -> some View {
        let versions = archive.versions?.versions ?? []
        StudyLabel(text: archive.created.formatted(date: .abbreviated, time: .shortened))
        if versions.isEmpty {
            FormWords(t("本机档案没有单列历史版本。", "This archive has no separate version history."))
            Button(t("查看报告", "Read report")) { desk.show(.report) }.buttonStyle(StudyAction())
        } else {
            FormWords(t("以下是报告生成时保存的各阶段稿件。判断修订和恢复请查看判断记录。",
                        "These are the saved stages of report generation. See claim history to restore a judgment."))
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(versions.indices.reversed()), id: \.self) { n in
                    let item = versions[n]
                    StudyLine(label: n == versions.count - 1 ? t("当前稿", "Current") : t("历史稿", "Earlier"),
                              title: t("第 \(n + 1) 稿", "Revision \(n + 1)") + " · " + t.status(item),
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
