import SparkCore
import SparkMobile
import SwiftUI

struct StudyJudgment: View {
    let episodes: Episodes
    @Bindable var desk: StudyDesk
    let archive: ResearchArchive
    let proofs: Bool
    @Environment(MobileSession.self) private var session
    @Environment(\.scenePhase) private var phase
    @StudyLanguage private var t
    @State private var editing = false
    @State private var saving = false
    @State private var failure = ""
    @State private var later = StudyDecision.Action.tomorrow
    @State private var keepReason = ""
    @State private var proof = 0
    @State private var verdict = false
    @State private var checkingSources = false

    private var claim: ResearchArchive.Claim? {
        archive.claims.first { $0.id == desk.reviewing } ?? archive.leadClaim(after: desk.decisions)
    }
    private var available: Bool {
        phase == .active && session.current?.isLocal == true && session.episodes === episodes && desk.archive?.id == archive.id
    }

    var body: some View {
        if let claim {
            let edits = desk.revisions(for: claim.id)
            let texts = [archive.studyText(claim)] + edits.map(\.text)
            VStack(alignment: .leading, spacing: 18) {
                if proofs {
                    passages
                } else {
                    content(claim, edits: edits, texts: texts)
                }
                if !failure.isEmpty { FormWords(failure) }
            }
            .disabled(saving)
            .sheet(isPresented: $verdict) {
                if available {
                    StudyVerdict(text: texts.last ?? "") { action in
                        verdict = false
                        save(action, claim: claim)
                    }
                }
            }
        } else { FormWords(t("这份报告没有可逐条复核的判断。", "No claims to review.")) }
    }

    @ViewBuilder private func content(_ claim: ResearchArchive.Claim, edits: [StudyDecision], texts: [String]) -> some View {
        let number = texts.count
        let current = texts.last ?? ""
        let citations = StudyDecision.currentCitations(for: claim.id, original: claim.citations, decisions: desk.decisions)
        let draft = desk.citationDraft
        let toggled: Set<Int> = draft?.archive == archive.id && draft?.claim == claim.id && draft?.revision == edits.last?.id
            ? draft?.toggled ?? [] : []
        let selected = StudyDecision.revisionCitations(original: claim.citations, current: citations, toggled: toggled)
        let edition = t("第 \(number) 版", "Version \(number)")
        switch desk.reviewStep {
        case .review:
            Menu {
                ForEach(archive.claims) { other in
                    Button(archive.studyText(other)) {
                        desk.reviewing = other.id
                        desk.citationDraft = nil
                        desk.proposed = ""; desk.reason = ""; keepReason = ""; failure = ""
                    }
                }
            } label: {
                let index = (archive.claims.firstIndex { $0.id == claim.id } ?? 0) + 1
                Label(t("判断 \(index) · \(edition)", "Claim \(index) · \(edition)"), systemImage: "chevron.down")
                    .font(.footnote.weight(.semibold)).foregroundStyle(Color.sparkPurple)
            }
            StudyTitle(text: claim.chapter.isEmpty ? archive.studyTitle : claim.chapter)
            StudyQuote(label: t("原判断", "Current judgment"), text: current, tone: .muted)
            HStack {
                StudyHeading(text: t("判断依据", "Evidence"))
                Button(t("全部材料", "All sources")) { desk.show(.materials) }.buttonStyle(RoomyButton()).layoutPriority(1)
            }
            references(claim, ids: citations)
            if let chart = StudyBreakdown(archive) { chart }
            objections(claim)
            if let last = desk.decisions.last(where: { $0.claim == claim.id }), last.action != .revise {
                StudyLabel(text: last.label(t))
                if !last.reason.isEmpty { FormWords(last.reason) }
            }
            StudyActions {
                Button(t("对照修订", "Compare and edit")) {
                    if desk.proposed.isEmpty {
                        desk.proposed = current
                        editing = true
                    }
                    desk.reviewStep = .revision
                }.buttonStyle(StudyAction())
                Button(t("保留判断", "Retain")) { desk.reviewStep = .keep }.buttonStyle(RoomyButton())
                Button(t("暂缓", "Defer")) { desk.reviewStep = .later }.buttonStyle(RoomyButton())
            }
            StudyActions {
                Button(t("继续查证", "Investigate")) { desk.show(.research) }
                Button(t("判断记录", "Claim history")) { desk.reviewStep = .history }
                Button(t("记录判断", "Record verdict")) { verdict = true }
            }.buttonStyle(RoomyButton())
        case .revision:
            Text(t("修订草稿", "Proposed revision")).font(.footnote.weight(.semibold)).foregroundStyle(Color.sparkAmber)
            StudyTitle(text: t("对照修订", "Review changes"))
            StudyQuote(label: t("修订前 · \(edition)", "Before · \(edition)"), text: current, tone: .muted)
            if editing {
                StudyField(title: t("拟修订", "Proposed text"), value: $desk.proposed, lines: 3)
                StudyField(title: t("修订理由", "Reason"), value: $desk.reason)
            } else {
                StudyQuote(label: t("拟修订 · 第 \(number + 1) 版", "Proposed · Version \(number + 1)"), text: desk.proposed, tone: .signal)
                FormWords(t("修订理由　", "Reason · ") + desk.reason)
            }
            Button(editing ? t("完成编辑", "Done") : t("编辑文字与理由", "Edit text and reason")) { editing.toggle() }.buttonStyle(RoomyButton())
            StudyActions {
                Button(t("确认前核对", "Review before saving")) { desk.reviewStep = .confirm }
                    .buttonStyle(StudyAction()).disabled(selected.isEmpty || !canRevise(current))
                Button(t("暂缓", "Defer")) { desk.reviewStep = .later }.buttonStyle(RoomyButton())
                back
            }
            recheck(claim, revision: edits.last?.id, selected: selected, toggled: toggled)
        case .confirm:
            Text(t("\(edition) → 第 \(number + 1) 版", "\(edition) → Version \(number + 1)"))
                .font(.footnote.weight(.semibold)).foregroundStyle(Color.sparkGreen)
            StudyTitle(text: t("保存为新版本？", "Save a new version?"))
            Text(verbatim: desk.proposed).passageFace().lineSpacing(8)
            StudyQuote(label: t("修订理由", "Reason"), text: desk.reason, tone: .muted)
            recheck(claim, revision: edits.last?.id, selected: selected, toggled: toggled)
            FormWords(t("旧版及其引用仍保留。修订仅保存在本机，不改写原报告。", "The old version and its references remain. Changes stay on this device and preserve the report."))
            StudyActions {
                Button(t("确认并保存第 \(number + 1) 版", "Save version \(number + 1)")) {
                    save(.revise, claim: claim, text: desk.proposed, reason: desk.reason,
                         citations: selected)
                }.buttonStyle(StudyAction()).disabled(selected.isEmpty || !canRevise(current))
                Button(t("返回编辑", "Edit")) { editing = true; desk.reviewStep = .revision }.buttonStyle(RoomyButton())
            }
        case .saved:
            if let last = desk.decisions.last(where: { $0.claim == claim.id }) {
                Text(last.action == .revise ? t("已确认 · \(edition)", "Confirmed · \(edition)") : last.label(t))
                    .font(.footnote.weight(.semibold)).foregroundStyle(Color.sparkGreen)
                StudyTitle(text: last.action == .revise ? t("\(edition)已保存", "\(edition) saved") : t("已记录本次复核", "Review saved"))
                Text(verbatim: current).passageFace().lineSpacing(8)
                if !last.reason.isEmpty { StudyQuote(label: t("本次复核", "Review"), text: last.reason) }
                StudyActions {
                    Button(t("查看版本记录", "Version history")) { desk.reviewStep = .history }.buttonStyle(StudyAction())
                    Button(t("阅读报告", "Read report")) { desk.show(.report) }.buttonStyle(RoomyButton())
                }
                StudyTracking(archive: archive, decisions: desk.decisions, showPreview: true)
                Button(t("回到主题", "Back to topic")) { desk.show(.overview) }.buttonStyle(RoomyButton())
            } else {
                FormWords(t("本次复核记录不可用，请重新核对。", "Review record unavailable. Please check again."))
                back
            }
        case .history:
            StudyLabel(text: t("判断记录", "Claim history"))
            StudyTitle(text: claim.chapter)
            if let recent = edits.last { FormWords(t("最近复核　", "Latest review · ") + recent.reason) }
            ForEach(Array(texts.indices.reversed()), id: \.self) { i in
                let date = i == 0 ? archive.created : edits[i - 1].date
                let label = t("第 \(i + 1) 版", "Version \(i + 1)") + (i == number - 1 ? t(" · 当前", " · Current") : "")
                StudyLine(label: label + "   " + date.formatted(date: .abbreviated, time: .omitted),
                          title: texts[i], detail: i == 0 ? "" : edits[i - 1].reason) {
                    desk.reviewStep = i == number - 1 ? .review : .previous(i)
                }
            }
            Button(t("查看当前报告", "View report")) { desk.show(.report) }.buttonStyle(RoomyButton())
            Button(t("报告生成记录", "Report drafts")) { desk.detail = .history }.buttonStyle(RoomyButton())
        case .previous(let i), .restore(let i):
            if texts.indices.contains(i), i < number - 1 {
                let restoring = desk.reviewStep == .restore(i)
                let date = i == 0 ? archive.created : edits[i - 1].date
                let citations = i == 0 ? claim.citations : edits[i - 1].citations
                StudyLabel(text: t("第 \(i + 1) 版", "Version \(i + 1)") + " · " + date.formatted(date: .abbreviated, time: .omitted))
                StudyTitle(text: restoring ? t("以这版为依据恢复？", "Restore this version?") : t("此前的判断", "Previous judgment"))
                StudyQuote(label: i == 0 ? t("原始判断", "Original") : edits[i - 1].reason, text: texts[i], tone: .muted)
                StudyHeading(text: t("原始依据", "Original evidence"))
                references(claim, ids: citations)
                StudyQuote(label: t("当前 · \(edition)", "Current · \(edition)"), text: current)
                if restoring {
                    FormWords(t("恢复将生成第 \(number + 1) 版，不覆盖历史。", "Restore creates version \(number + 1) and preserves history."))
                    StudyActions {
                        Button(t("确认恢复", "Confirm restore")) {
                            save(.revise, claim: claim, text: texts[i], reason: t("恢复第 \(i + 1) 版", "Restored version \(i + 1)"), citations: citations)
                        }.buttonStyle(StudyAction()).disabled(citations?.isEmpty == true)
                        Button(t("取消", "Cancel")) { desk.reviewStep = .previous(i) }.buttonStyle(RoomyButton())
                    }
                } else {
                    Button(t("恢复这一版", "Restore this version")) { desk.reviewStep = .restore(i) }.buttonStyle(StudyAction())
                    Button(t("返回版本记录", "History")) { desk.reviewStep = .history }.buttonStyle(RoomyButton())
                }
            } else { back }
        case .keep:
            StudyLabel(text: edition)
            StudyTitle(text: t("保留原判断", "Retain judgment"))
            Text(verbatim: current).passageFace().lineSpacing(8)
            FormWords(t("新证据会留在材料中。记录原因，不创建新版本。", "Keep the evidence and record why without creating a version."))
            StudyField(title: t("暂时保留的理由", "Reason for retaining"), value: $keepReason, lines: 3)
            StudyActions {
                Button(t("确认保留", "Retain")) { save(.keep, claim: claim, reason: keepReason) }
                    .buttonStyle(StudyAction()).disabled(keepReason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                back
            }
        case .later:
            StudyLabel(text: t("暂缓判断", "Defer"))
            StudyTitle(text: t("何时再检查这项判断？", "When should this be reviewed?"))
            FormWords(t("保留\(edition)，只更改复核时间。", "Keep \(edition) and change the review date."))
            StudyActions {
            ForEach([StudyDecision.Action.tomorrow, .week, .evidence], id: \.self) { item in
                Button { later = item } label: {
                    Text(item == .tomorrow ? t("明天", "Tomorrow") : item == .week ? t("一周后", "In one week") : t("收到新证据时", "When new evidence arrives"))
                }.buttonStyle(StudyAction(selected: later == item, primary: false))
                    .accessibilityAddTraits(later == item ? .isSelected : [])
            }
            }
            FormWords(t("仅在本机记录，不发送系统提醒。等待新证据时可手动重新核对。", "Recorded locally without notifications. Recheck manually when evidence arrives."))
            StudyActions {
                Button(t("安排复核", "Schedule")) { save(later, claim: claim) }.buttonStyle(StudyAction())
                back
            }
        }
    }

    @ViewBuilder private func recheck(_ claim: ResearchArchive.Claim, revision: UUID?, selected: [Int], toggled: Set<Int>) -> some View {
        if selected.isEmpty {
            FormWords(t("请在下方勾选至少一条原段作为本版依据。", "Select at least one passage below for this revision."))
        }
        DisclosureGroup(t("再看一次原段", "Recheck passages"), isExpanded: $checkingSources) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(claim.citations, id: \.self) { id in
                    let checked = selected.contains(id)
                    Button {
                        desk.citationDraft = (archive.id, claim.id, revision, toggled.symmetricDifference([id]))
                    } label: {
                        Label(t("本版引用 E\(id)", "Cite E\(id) in this revision"),
                              systemImage: checked ? "checkmark.circle.fill" : "circle")
                    }.buttonStyle(RoomyButton()).accessibilityAddTraits(checked ? .isSelected : [])
                    references(claim, ids: [id])
                }
                if let chart = StudyBreakdown(archive) { chart }
            }
        }.font(.subheadline.weight(.medium))
    }

    private var back: some View {
        Button(t("返回复核", "Back to review")) { desk.reviewStep = .review }.buttonStyle(RoomyButton())
    }

    private func canRevise(_ current: String) -> Bool {
        let value = desk.proposed.trimmingCharacters(in: .whitespacesAndNewlines)
        return !value.isEmpty && value != current && !desk.reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @ViewBuilder private func objections(_ claim: ResearchArchive.Claim) -> some View {
        let issues = archive.versions?.issues.filter { $0.target.id == claim.id } ?? []
        ForEach(issues.indices, id: \.self) { i in
            StudyQuote(label: t("异议", "Objection"), text: issues[i].objection, tone: .warm)
            StudyQuote(label: t("处理理由", "Reasoning"), text: issues[i].decision.reason)
            if !issues[i].result.isEmpty { Text(verbatim: issues[i].result).textSelection(.enabled) }
        }
    }

    @ViewBuilder private func references(_ claim: ResearchArchive.Claim, ids: [Int]?) -> some View {
        if let numbers = ids {
            passages(for: claim, numbers: numbers)
        } else {
            FormWords(t("该版未单独记录引用，无法确认原始依据。", "This version has no saved reference list."))
        }
    }

    @ViewBuilder private func passages(for claim: ResearchArchive.Claim, numbers: [Int]) -> some View {
        if numbers.isEmpty { FormWords(t("此项没有可定位的原段。", "No linked passage.")) }
        ForEach(numbers, id: \.self) { id in
            if let ref = archive.readingLine("[E\(id)]").references.first, let title = ref.title,
               let excerpt = archive.excerpt(evidence: id),
               let anchor = archive.evidence?.anchors.first(where: { $0.claim == claim.id && $0.evidence == id }) {
                let passage = String(excerpt.drop(while: { $0 != "\n" }).dropFirst())
                DisclosureGroup {
                    StudyPassage(episodes: episodes, desk: desk, archive: archive, index: anchor.source - 1, text: passage)
                } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        StudyLabel(text: "E\(id) · " + title)
                        Text(verbatim: passage).passageFace().lineSpacing(5).lineLimit(3)
                    }
                }
                StudyRule()
            } else { FormWords(t("原段暂不可用，请重新查证。", "Passage unavailable. Please recheck.")) }
        }
    }

    @ViewBuilder private var passages: some View {
        let anchors = archive.evidence?.anchors ?? []
        StudyHeading(text: archive.studyTitle)
        StudyRule()
        if anchors.indices.contains(proof) {
            let anchor = anchors[proof]
            let item = archive.claims.first { $0.id == anchor.claim }
            HStack {
                StudyHeading(text: item?.chapter ?? "")
                Text("\(proof + 1) / \(anchors.count)").monospacedDigit().fixedSize()
            }
            if let excerpt = archive.excerpt(evidence: anchor.evidence), let sources = archive.excerpts,
               sources.indices.contains(anchor.source - 1) {
                StudyPassage(episodes: episodes, desk: desk, archive: archive, index: anchor.source - 1,
                             text: String(excerpt.drop(while: { $0 != "\n" }).dropFirst()), prominent: true)
                FormWords(sources[anchor.source - 1].title)
            }
            HStack {
                Button(t("上一条", "Previous")) { proof -= 1 }.disabled(proof == 0)
                Spacer()
                Button(t("记录判断", "Record verdict")) { desk.reviewing = anchor.claim; verdict = true }.disabled(item == nil)
                Spacer()
                Button(t("下一条", "Next")) { proof += 1 }.disabled(proof + 1 >= anchors.count)
            }.buttonStyle(RoomyButton())
            if let last = desk.decisions.last(where: { $0.claim == anchor.claim }) { StudyLabel(text: last.label(t)) }
        } else { FormWords(t("暂无可核对的原段。", "No passages available.")) }
        StudyRule()
        Button(t("查看全部材料", "All sources")) { desk.show(.materials) }.buttonStyle(RoomyButton())
    }

    private func save(_ action: StudyDecision.Action, claim: ResearchArchive.Claim, text: String = "", reason: String = "", citations: [Int]? = nil) {
        guard available, !saving, let access = episodes.citationAccess else { return }
        saving = true
        let previous = desk.decisions.last?.id
        Task { @MainActor in
            defer { saving = false }
            do {
                let updated = try await episodes.recordDecision(archive, claim: claim.id, action: action, text: text, reason: reason, after: previous, citations: citations, access: access)
                guard available, episodes.citationAccess == access else { return }
                desk.reviewing = claim.id
                desk.citationDraft = nil
                desk.decisions = updated
                desk.proposed = ""; desk.reason = ""; keepReason = ""; failure = ""
                if !proofs { desk.reviewStep = .saved }
            } catch {
                guard available, episodes.citationAccess == access else { return }
                if await episodes.readableReport(archive) {
                    failure = t("未保存，请返回主题重新核对档案和版本。", "Not saved. Reopen the topic and verify its version.")
                } else { desk.archive = nil }
            }
        }
    }
}

extension StudyDecision {
    func label(_ t: StudyWords) -> String {
        switch action {
        case .revise: t("已确认修订", "Revised")
        case .keep: t("保留原判断", "Retained")
        case .tomorrow, .week: t("安排复核", "Scheduled") + " · " + (due?.formatted(date: .abbreviated, time: .omitted) ?? "")
        case .evidence: t("等待新证据", "Awaiting evidence")
        case .valid: t("仍然成立", "Still valid")
        case .uncertain: t("有待验证", "Uncertain")
        case .rejected: t("不再成立", "Rejected")
        }
    }
}

struct StudyVerdict: View {
    let text: String
    let choose: (StudyDecision.Action) -> Void
    @StudyLanguage private var t
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    StudyTitle(text: t("复核我的判断", "Review my judgment"))
                    Spacer()
                    Button(t("关闭", "Close")) { dismiss() }
                }
                Text(verbatim: text).lineSpacing(7)
                ForEach([StudyDecision.Action.valid, .uncertain, .rejected], id: \.self) { action in
                    Button {
                        choose(action)
                    } label: {
                        Text(action == .valid ? t("仍然成立", "Still valid") : action == .uncertain ? t("有待验证", "Uncertain") : t("不再成立", "Rejected"))
                            .frame(maxWidth: .infinity)
                    }.buttonStyle(StudyAction(selected: false, primary: false))
                }
                FormWords(t("选择只保存在本机。", "Your choice stays on this device."))
            }.padding(22)
        }.presentationDetents([.medium, .large])
    }
}
