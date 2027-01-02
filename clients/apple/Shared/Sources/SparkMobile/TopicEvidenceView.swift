import SparkCore
import SwiftUI

/// The caller supplies a freshly permission-checked projection and platform-specific citation navigation.
public struct TopicEvidenceView<Reading: View, Source: View>: View {
    private let page: BrainTopicPage
    private let visit: (UUID) -> Void
    private let source: (Int) -> Source
    private let reading: (ResearchArchive.Claim) -> Reading
    @Environment(\.locale) private var locale
    @State private var counter: Int?
    @State private var focus = "all"
    @State private var selected: String?

    public init(_ page: BrainTopicPage, visit: @escaping (UUID) -> Void,
                @ViewBuilder source: @escaping (Int) -> Source,
                @ViewBuilder reading: @escaping (ResearchArchive.Claim) -> Reading) {
        self.page = page
        self.visit = visit
        self.source = source
        self.reading = reading
    }

    private func t(_ zh:String, _ en:String) -> String {
        locale.language.languageCode == .english ? en : zh
    }

    public var body: some View {
        VStack(alignment:.leading,spacing:12) {
            if !page.questions.isEmpty {
                Text(t("未决问题","Open questions")).font(.headline)
                ForEach(page.questions,id:\.self) { Text(verbatim:$0).textSelection(.enabled) }
            }
            if !page.impacted.isEmpty {
                Text(t("新证据或来源变动涉及 \(page.impacted.count) 项判断，需复核。","\(page.impacted.count) claims need review after changes."))
                    .foregroundStyle(.orange)
            }
            if !page.counterpoints.isEmpty {
                DisclosureGroup(t("反证与裁决","Counterevidence and rulings")+" · "+String(page.counterpoints.count)) {
                    ForEach(page.counterpoints.indices,id:\.self) { index in
                        let row = page.counterpoints[index]
                        let opened = Binding(get:{ counter == index },set:{ counter = $0 ? index : nil })
                        DisclosureGroup(isExpanded:opened) {
                            if counter == index {
                                VStack(alignment:.leading,spacing:8) {
                                    if let issue = row.issue { Text(verbatim:issue).textSelection(.enabled) }
                                    Text(verbatim:row.reason).foregroundStyle(.secondary).textSelection(.enabled)
                                    if let item = page.entries.first(where:{ $0.id == row.claim }) {
                                        Text(verbatim:item.claim.text).textSelection(.enabled)
                                    }
                                    source(row.evidence)
                                }.padding(.vertical,6)
                            }
                        } label: {
                            let chapter = row.chapter.map { t("第 \($0) 章","Chapter \($0)") } ?? ""
                            Text(verbatim:["E\(row.evidence)",row.claim.isEmpty ? chapter : row.claim,
                                           disposition(row.outcome)].filter { !$0.isEmpty }.joined(separator:" · "))
                        }
                    }
                }
            }
            if !page.entries.isEmpty {
                Picker(t("判断","Claims"),selection:$focus) {
                    Text(t("全部","All")).tag("all")
                    Text(t("事实","Fact")).tag("事实")
                    Text(t("观点","Opinion")).tag("观点")
                    Text(t("假设","Hypothesis")).tag("假设")
                    Text(t("待核","Check")).tag("check")
                }.pickerStyle(.segmented).labelsHidden()
                let shown = page.entries.filter {
                    focus == "all" || $0.claim.kind.rawValue == focus ||
                        (focus == "check" && ($0.affected || $0.claim.needsReview || $0.confidence == .contested))
                }
                if shown.isEmpty { Text(t("此分类暂无判断","No claims here")).foregroundStyle(.secondary) }
                ForEach(shown) { entry in
                    let expanded = Binding(get:{ selected == entry.id },set:{ selected = $0 ? entry.id : nil })
                    DisclosureGroup(isExpanded:expanded) {
                        if selected == entry.id {
                            VStack(alignment:.leading,spacing:9) {
                                reading(entry.claim)
                                evidence(entry)
                            }.padding(.vertical,8)
                        }
                    } label: {
                        HStack(alignment:.firstTextBaseline,spacing:6) {
                            if let grade = entry.confidence {
                                Text(gradeLabel(grade))
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal,6).padding(.vertical,2)
                                    .foregroundStyle(gradeColor(grade))
                                    .background(gradeColor(grade).opacity(0.14),in:.capsule)
                            }
                            Text(verbatim:entry.claim.text).lineLimit(2).multilineTextAlignment(.leading)
                        }
                    }
                }
            }
            if page.timeline.count > 1 {
                Text(t("主题时间线","Topic timeline")).font(.headline)
                ForEach(page.timeline) { version in
                    let label = version.date.formatted(date:.abbreviated,time:.shortened)
                    let state = version.confirmed ? t("跟踪基准","Confirmed baseline") : version.tally.map { t("部分签发 \($0.signed)/\($0.total)","Partly signed \($0.signed)/\($0.total)") } ?? status(version.status)
                    Button(label + " · " + state) { visit(version.id) }.disabled(version.id == page.id)
                }
            }
            if !page.links.isEmpty {
                Text(t("与其他研究的关系","Related research")).font(.headline)
                ForEach(page.links) { row in
                    let basis = row.sameObservation.isEmpty ? t("共享样本","Shared sample") : t("同一观测","Same observation")
                    Button { visit(row.id) } label: {
                        Text(verbatim:basis+" · "+String(row.question.prefix(90))).multilineTextAlignment(.leading)
                    }
                }
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }

    private func disposition(_ value: ResearchPipeline.Resolution.Outcome) -> String {
        switch value {
        case .addressed: t("正文已回应","Addressed in text")
        case .incomparable: t("条件不可比","Incomparable")
        case .duplicate: t("同源转述","Duplicate source")
        case .revise: t("需要修订","Revision needed")
        case .pending: t("待核","Pending")
        }
    }

    private func status(_ value: ResearchVersions.Status) -> String {
        switch value {
        case .draft: t("草稿","Draft")
        case .partial: t("阶段报告","Interim")
        case .published: t("正式报告","Published")
        }
    }

    private func gradeLabel(_ value: ResearchVersions.ConfidenceGrade) -> String {
        switch value {
        case .verified: t("已核实","Verified")
        case .conditional: t("有条件推论","Conditional")
        case .contested: t("存在未决反证","Contested")
        }
    }

    private func gradeColor(_ value: ResearchVersions.ConfidenceGrade) -> Color {
        switch value {
        case .verified: .green
        case .conditional: .blue
        case .contested: .orange
        }
    }

    private func refs(_ ids:[Int]) -> String { ids.map { "E\($0)" }.joined(separator:" + ") }

    @ViewBuilder private func evidence(_ entry:BrainTopicPage.Entry) -> some View {
        if let grade = entry.confidence {
            Text(t("置信分级","Confidence grade")+" · "+gradeLabel(grade))
                .foregroundStyle(gradeColor(grade))
        }
        if let counterAnchors = entry.counterAnchors, !counterAnchors.isEmpty {
            Text(t("未决反证句锚点","Unresolved counter-anchors")+" · "+counterAnchors.map { "E\($0.passage)#S\($0.sentence)" }.joined(separator:", "))
                .foregroundStyle(.orange)
        }
        if entry.affected { Text(t("本项或上游判断需要复核","Review this claim or its dependencies")).foregroundStyle(.orange) }
        if !entry.invalid.isEmpty {
            Text(t("失效或待复查","Unavailable or changed")+" · "+refs(entry.invalid)).foregroundStyle(.orange)
        }
        if !entry.groups.isEmpty {
            Text(t("已核实的观测","Verified observations")+" · "+entry.groups.map(refs).joined(separator:" / "))
        }
        if !entry.shared.isEmpty {
            Text(t("共享样本","Shared samples")+" · "+entry.shared.map(refs).joined(separator:" / "))
        }
        if !entry.unknown.isEmpty {
            Text(t("独立性未核实","Independence unverified")+" · "+refs(entry.unknown)).foregroundStyle(.secondary)
        }
        ForEach(entry.parts,id:\.part) { part in
            let sets = part.alternatives.map(refs).joined(separator:t(" 或 "," or "))
            Text(t("第 \(part.part) 句的依据","Support for clause \(part.part)")+" · "+sets)
        }
        if !entry.pivotal.isEmpty {
            Text(t("移除以下任一组，至少一句失去已记录的依据","Removing any of these groups leaves a clause unsupported"))
            ForEach(entry.pivotal,id:\.self) { group in
                Text(verbatim:refs(group)+" → "+entry.unsupported(removing:Set(group)).map { t("第 \($0) 句","Clause \($0)") }.joined(separator:", "))
            }
        }
        if !entry.coverageComplete {
            Text(t("本版缺少完整的逐句证据组记录。","This edition lacks a complete clause-level record.")).font(.caption).foregroundStyle(.secondary)
        }
    }
}
