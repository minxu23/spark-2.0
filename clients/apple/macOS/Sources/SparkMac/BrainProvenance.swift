import Foundation
import SparkCore
import SwiftUI

/// Local-only. A fresh permission and anchor check is required for every save.
struct BrainProvenance: View {
    let item: ResearchArchive
    let workspace: Workspace
    let jobs: LibraryJobs
    let library: LibraryLocation?
    let updated: (ResearchArchive) -> Void
    @State private var number = 0
    @State private var selectedClaim = ""
    @State private var origin = ""
    @State private var sample = ""
    @State private var conditions = ""
    @State private var reason = ""
    @State private var action = ObservationReview.Action.unresolved
    @State private var message = ""
    @State private var detail:Int?
    @State private var profile = SourceProfile()

    private struct SourceProfile {
        var author = "", role = "", methods = "", data = "", interests = ""
        var hasPublication = false, hasCollection = false
        var published = Date.now, collected = Date.now
        var disclosure: ObservationReview.Disclosure? {
            func field(_ string:String) -> String? {
                let value = string.trimmingCharacters(in:.whitespacesAndNewlines)
                return value.isEmpty ? nil : value
            }
            guard hasPublication || hasCollection ||
              [author,role,methods,data,interests].contains(where:{field($0) != nil}) else { return nil }
            return .init(author:field(author),role:field(role),methods:field(methods),data:field(data),
                         interests:field(interests),published:hasPublication ? published : nil,collected:hasCollection ? collected : nil)
        }
    }

    private var numbers:[Int] { Set(item.evidence?.anchors.map(\.evidence) ?? []).sorted() }

    private func source() -> (ResearchEvidence.Source, ResearchEvidence.Anchor, ReviewScope.Material)? {
        guard let library, library == workspace.local?.location,
              let graph = item.evidence, let a = graph.anchors.first(where:{ $0.evidence == number && (selectedClaim.isEmpty || $0.claim == selectedClaim) }),
              a.source > 0, a.source <= graph.sources.count, let inputs = item.inputs,
              a.source <= inputs.ids.count else { return nil }
        let id = inputs.ids[a.source-1]
        guard jobs.organization.entries[id]?.folded != true else { return nil }
        let article = LocalLibrary.researchNote(id,at:library)
        guard let article else { return nil }
        let text = ReviewScope.Material(article,localLibrary:true)
        guard !text.withheld, !text.restricted, text.permission == .modelAllowed,
              text.evidenceSource == graph.sources[a.source-1], a.matches(text.paragraphs) else { return nil }
        return (text.evidenceSource,a,text)
    }

    private func resetForm() {
        origin = ""; sample = ""; conditions = ""; reason = ""; message = ""; action = .unresolved
        profile = SourceProfile()
    }

    @ViewBuilder private var disclosureFields:some View {
        DisclosureGroup("来源与披露信息") {
            TextField("作者或组织",text:$profile.author)
            TextField("披露身份",text:$profile.role)
            TextField("研究方法",text:$profile.methods)
            TextField("数据可见范围",text:$profile.data)
            TextField("利益关系",text:$profile.interests)
            Toggle("已知发表日期",isOn:$profile.hasPublication)
            if profile.hasPublication { DatePicker("发表",selection:$profile.published,displayedComponents:.date) }
            Toggle("已知收录日期",isOn:$profile.hasCollection)
            if profile.hasCollection { DatePicker("收录",selection:$profile.collected,displayedComponents:.date) }
        }
    }

    private func original(_ w:ResearchTrace.Window) -> String? {
        guard let library, workspace.local?.location == library,
              let inputs = item.inputs, let graph = item.evidence,
              w.source > 0, w.source <= inputs.ids.count, w.source <= graph.sources.count else { return nil }
        let id = inputs.ids[w.source-1]
        guard jobs.organization.entries[id]?.folded != true, let article = LocalLibrary.researchNote(id,at:library) else { return nil }
        let material = ReviewScope.Material(article,localLibrary:true)
        let hidden = Set(jobs.organization.entries.compactMap { $0.value.folded ? $0.key : nil })
        guard ResearchCalibration.permitted(item,claims:[],location:library,hidden:hidden),
              !material.withheld, !material.restricted, material.permission == .modelAllowed,
              material.evidenceSource == graph.sources[w.source-1], let quote = w.quote(material.paragraphs) else { return nil }
        return material.title+"\n"+quote
    }

    @ViewBuilder private func decision(_ window:ResearchTrace.Window, trace:ResearchTrace) -> some View {
        let results = (trace.resolutions ?? []).filter { $0.evidence == window.id }
        Button(detail == window.id ? "收起" : (results.isEmpty ? "查看原段" : "查看原段与异议处置")) {
            detail = detail == window.id ? nil : window.id
        }.buttonStyle(.link)
        if detail == window.id {
            if let text = original(window) {
                Text(verbatim:text).textSelection(.enabled)
                ForEach(results.indices,id:\.self) { i in
                    let result = results[i]
                    Text(result.claim+" · "+result.outcome.label).font(.headline)
                    if let issue = result.issue { Text(verbatim:issue) }
                    Text(verbatim:result.reason)
                }
                if results.isEmpty { Text("此段没有可查的主编处置记录。").foregroundStyle(.secondary) }
            } else { Text("原段不可用或版本已变化，请重新核对。") }
        }
    }

    var body: some View {
        DisclosureGroup("证据去向与原始观测") {
            if let trace = item.trace {
                Text("候选 \(trace.windows.count) 段 · 精读保留 \(trace.retained.count) 段 · 最终引用 \(numbers.count) 段")
                DisclosureGroup("查看全部原段的去向") {
                    ScrollView {
                        LazyVStack(alignment:.leading) {
                            ForEach(trace.windows,id:\.id) { w in
                                let states = trace.deliveries.compactMap { d -> String? in
                                    let state = d.inclusion(w.id)
                                    guard state != .absent else { return nil }
                                    return (d.answered == true ? "" : "回执未知 · ") + d.stage + (d.target.isEmpty ? "" : " · "+d.target)
                                        + (state == .full ? "（原文）" : state == .partial ? "（片段）" : "（编号）")
                                }
                                Text("E\(w.id) · 资料\(w.source) 第\(w.paragraph)段 · " +
                                     (trace.retained.contains(w.id) ? "精读保留" : "未保留") +
                                     (numbers.contains(w.id) ? " · 已引用" : " · 未引用"))
                                decision(w,trace:trace)
                                Text(states.isEmpty ? "未送达" : states.joined(separator:"、")).foregroundStyle(.secondary)
                            }
                        }
                    }.frame(maxHeight:250)
                }
                if let selection = trace.selection {
                    Text("\(selection.rounds.count) 轮 · 初选 \(selection.selected.count) 篇 · \(selection.stop)")
                    if selection.refinedAfterSelection == true { Text("选材后补充过研究条件，本次保留原检索范围。") }
                    if let final = selection.approved {
                        Text("确认 \(final.count) 篇 · 移出 \(Set(selection.selected).subtracting(final).count) 篇 · 补入 \(Set(final).subtracting(selection.selected).count) 篇")
                    }
                    if let scanned = selection.scanned, let indexed = selection.indexed {
                        Text("扫描 \(scanned) 篇 · 索引 \(indexed) 篇 · 调用 \(selection.calls ?? 0)/\(selection.callLimit ?? 0)")
                    }
                    DisclosureGroup("必答点与待核对照") {
                        Text(verbatim:(selection.questions+(selection.counterQuestions ?? [])).joined(separator:"\n"))
                    }
                }
            }
            Picker("核对引文",selection:$number) {
                Text("选择引文").tag(0)
                ForEach(numbers,id:\.self) { Text("E\($0)").tag($0) }
            }.onChange(of:number) { _,_ in
                selectedClaim = ""; resetForm()
            }
            if number != 0 {
                Picker("适用判断",selection:$selectedClaim) {
                    Text("此段全部判断").tag("")
                    ForEach(item.evidence?.anchors.filter { $0.evidence == number } ?? [],id:\.claim) { a in
                        Text(a.claim).tag(a.claim)
                    }
                }.onChange(of:selectedClaim) { _,_ in resetForm() }
            }
            if let (_,a,text) = source() {
                Text(text.title+" · 第\(a.paragraph)段").font(.headline)
                Text(verbatim:String(text.paragraphs[a.paragraph-1].dropFirst(a.offset).prefix(a.length)))
                if let trace = item.trace {
                    let stages = trace.deliveries.filter { $0.answered == true && $0.inclusion(number) == .full }.map(\.stage)
                    Text("原文出现于 " + stages.joined(separator:"、")).foregroundStyle(.secondary)
                }
                Text(a.observation == nil ? "尚未核实独立性" : "已核实观测 · "+String(a.observation!.prefix(10)))
                Picker("处置",selection:$action) {
                    ForEach(ObservationReview.Action.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }
                TextField("原始出处和实验编号，同一观测复用同一个编号",text:$origin)
                TextField("共享样本或对照，未知留空",text:$sample)
                TextField("对象、时间、基线、指标与单位",text:$conditions)
                disclosureFields
                TextField("核对依据、修订或拆分理由",text:$reason)
                Button("保存本机核实记录") { save() }.disabled(reason.isEmpty)
            } else if number != 0 { Text("原文不可用或已变化，请刷新资料库后重新选择引文。") }
            Text(message)
        }.font(.callout)
    }

    private func save() {
        do {
            guard let (document,anchor,_) = source(), let library else { throw LibraryIssue.changed }
            let folder = try ResearchFiles.folder(library)
            guard var current = try ResearchArchive.load(in:folder).first(where:{ $0.id == item.id }),
                  current.originReviews == item.originReviews else { throw LibraryIssue.changed }
            let review = try ObservationReview(source:document,anchor:anchor,origin:origin,sample:sample,
                conditions:conditions,reason:reason,action:action,specific:!selectedClaim.isEmpty,disclosure:profile.disclosure)
            try current.record(review)
            try current.save(in:folder)
            updated(current)
            message = "已保存，原文和报告正文保持原样。"
        } catch { message = error.localizedDescription + " 请重新核对来源或刷新档案。" }
    }
}

private extension ResearchPipeline.Resolution.Outcome {
    var label:String {
        switch self {
        case .addressed: "正文已处理"
        case .incomparable: "条件不可比"
        case .duplicate: "同源证据"
        case .revise: "应修订"
        case .pending: "待核"
        }
    }
}
