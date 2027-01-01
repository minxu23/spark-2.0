import Foundation
import SwiftUI
import SparkCore

/// This surface has no model or network dependency. Never claim full coverage of a
/// library from the recent-items list. The report remains locked until an explicit review.
struct BrainTodayPanel: View {
    let workspace: Workspace
    let jobs: LibraryJobs
    let location: LibraryLocation
    let ids: [String]

    private struct Row: Identifiable {
        let source: String
        let proposal: SparkBrain.Proposal
        var id:String { proposal.id }
    }
    @State private var rows = [Row]()
    @State private var expanded:String?
    @State private var message = ""
    @State private var active = true
    @State private var run = UUID()
    @State private var prefs:SparkBrain.Tracking?

    private var hidden:Set<String> {
        Set(jobs.organization.entries.compactMap { $0.value.folded ? $0.key : nil })
    }
    private var scope:SparkBrain.Scope {
        BrainSubjectSettings.personal(location)
    }
    private var storage:String { "Spark.Brain.Today."+scope.space }
    private var visible:[Row] {
        rows.filter { row in
            !hidden.contains(row.source) && (prefs?.later[row.id] ?? .distantPast) <= .now &&
                prefs?.confirmed.contains(row.id) != true
        }
    }

    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                Button(active ? "停止核对" : "重新核对最近收录与研究判断") {
                    if active { active = false; run = UUID(); message = "已停止，可重新核对。" }
                    else { active = true; run = UUID() }
                }.buttonStyle(.link)
                if active { ProgressView().controlSize(.small) }
            }
            BrainWatchList(workspace:workspace,jobs:jobs,location:location,ids:ids,scope:scope).id(scope)
            if !message.isEmpty { Text(message).font(.callout).foregroundStyle(.secondary) }
            ForEach(visible) { row in
                let change = row.proposal
                DisclosureGroup(isExpanded:Binding(get:{ expanded == row.id },set:{ expanded = $0 ? row.id : nil })) {
                    if expanded == row.id, let material = reopen(row), let comparison = comparison(row,with:material) {
                        Text(verbatim:material.title).font(.headline)
                        Text("原判断").font(.caption).foregroundStyle(.secondary)
                        Text(verbatim:comparison.claims)
                        if let passage = comparison.passage {
                            Text("新资料原段 · 影响方向待核").font(.caption).foregroundStyle(.secondary)
                            Text(verbatim:passage).lineLimit(6)
                        } else {
                            Text("原引文位置已变化，请打开资料核对。").foregroundStyle(.secondary)
                        }
                        if !change.dependent.isEmpty {
                            Text("还要复核 "+change.dependent.sorted().joined(separator:"、"))
                        }
                        ViewThatFits {
                            HStack { actions(row) }
                            VStack(alignment:.leading) { actions(row) }
                        }
                    } else {
                        Text("来源或权限已变化，请刷新资料库后重新核对。")
                    }
                } label: {
                    Text(change.reason + (prefs?.read.contains(row.id) == true ? " · 已阅" : ""))
                }
            }
        }.padding(.top,12)
        .task(id:run) {
            guard active else { return }
            await refresh()
        }
        .onChange(of:scope) { clear(); prefs = nil; active = true; run = UUID() }
        .onChange(of:workspace.local?.generation) { clear(); active = true; run = UUID() }
        .onChange(of:hidden) { clear(); active = true; run = UUID() }
        .onChange(of:ids) { clear(); active = true; run = UUID() }
    }

    private func clear() { run = UUID(); active = false; rows = []; message = ""; expanded = nil }

    @ViewBuilder private func actions(_ row:Row) -> some View {
        Button("查看原文") {
            guard let material = reopen(row),
                  let article = workspace.articles.first(where:{ $0.id == row.source }),
                  ReviewScope.Material(article,localLibrary:true) == material else {
                message = "请刷新资料库后重新打开原文。"; return
            }
            workspace.open(article)
        }
        Button("发起复核") {
            guard let fresh = reopen(row), comparison(row,with:fresh) != nil else { clear(); message = "资料已变化，请重新核对。"; return }
            workspace.brainSource = row.source
            workspace.brainReview = row.proposal.report
            workspace.show(.page(.overview), fresh: true)
        }
        if prefs?.read.contains(row.id) != true {
            Button("已阅") { record(row,later:false) }
        }
        Button("明天再看") { record(row,later:true) }
    }

    private func record(_ row:Row, later:Bool) {
        guard var updated = prefs, updated.scope == scope, reopen(row) != nil else { message = "来源已变化，请重新核对。"; return }
        updated.acknowledge(row.id, postpone:later ? Calendar.current.date(byAdding:.day,value:1,to:.now) : nil)
        guard let data = try? JSONEncoder().encode(updated) else { return }
        UserDefaults.standard.set(data,forKey:storage)
        prefs = updated
    }

    private func reopen(_ row:Row) -> ReviewScope.Material? {
        guard workspace.local?.location == location, !hidden.contains(row.source),
              let article = LocalLibrary.researchNote(row.source,at:location) else { return nil }
        let text = ReviewScope.Material(article,localLibrary:true)
        guard !text.withheld, !text.restricted, text.permission == .modelAllowed,
              text.evidenceSource.document == row.proposal.document, text.evidenceSource.revision == row.proposal.revision else { return nil }
        return text
    }

    private func comparison(_ row:Row, with material:ReviewScope.Material) -> (claims:String,passage:String?)? {
        guard let folder = try? ResearchFiles.folder(location),
              let archives = try? ResearchArchive.load(in:folder),
              let active = try? BrainEditions.baselines(archives,folder:folder),
              let note = active.first(where:{ $0.id == row.proposal.report }),
              let evidence = note.evidence,
              row.proposal.direct.isDisjoint(with:evidence.unlocated) else { return nil }
        let claims = note.claims.filter { row.proposal.direct.contains($0.id) }
        let cited = evidence.anchors.filter { row.proposal.direct.contains($0.claim) }
        guard !claims.isEmpty, Set(claims.map(\.id)) == row.proposal.direct,
              Set(cited.map(\.claim)) == row.proposal.direct,
              cited.allSatisfy({ $0.source > 0 && $0.source <= evidence.sources.count &&
                  !evidence.sources[$0.source-1].external && !evidence.sources[$0.source-1].restricted }),
              ResearchCalibration.permitted(note,claims:claims,location:location,hidden:hidden) else { return nil }
        let paragraph = row.proposal.changedCitation ? nil : material.paragraphs.first { text in
            note.relatedTopic(text) && note.matches(text).contains { row.proposal.direct.contains($0.id) }
        }
        return (claims.map { $0.id+"　"+$0.text }.joined(separator:"\n"),paragraph)
    }

    private func refresh() async {
        let epoch = run, excluded = hidden, input = ids, location = location, generation = workspace.local?.generation
        let space = scope.space
        message = ""; rows = []; expanded = nil
        defer { if epoch == run { active = false } }
        let stored = UserDefaults.standard.data(forKey:storage).flatMap { try? JSONDecoder().decode(SparkBrain.Tracking.self,from:$0) }
        prefs = stored?.scope == scope ? stored : .init(scope:scope)
        let task = Task.detached(priority:.utility) { () throws -> ([Row],Int,Int,Int,Int,Bool) in
            let folder = try ResearchFiles.folder(location)
            let notes = try ResearchArchive.load(in:folder)
            let tracked = try BrainEditions.baselines(notes,folder:folder)
            guard !tracked.isEmpty else { return ([], 0, 0, 0, 0, false) }
            let index = BrainPersistentIndex(folder: folder)
            let pending = try await index.pendingDocuments(scopeSpace: space, archiveIDs: Set(tracked.map(\.id)))
            let window = Set(input).union(pending).subtracting(excluded)
            let recent = window.sorted().compactMap { LocalLibrary.researchNote($0, at: location) }
            let needed = Set(tracked.flatMap { $0.inputs?.ids ?? [] }).subtracting(window).subtracting(excluded)
            let originals = needed.sorted().compactMap { LocalLibrary.researchNote($0, at: location) }
            let missingDocs = window.union(needed).subtracting((recent + originals).map(\.id))
            let report = try await BrainAutoMonitor.run(scopeSpace: space, articles: recent, hidden: excluded, baselines: tracked, index: index, originals: originals, missing: missingDocs)
            let items = report.proposals.map { stored in
                let proposal = SparkBrain.Proposal(
                    id: stored.id, document: stored.document, revision: stored.revision,
                    report: stored.report, direct: Set(stored.direct), dependent: Set(stored.dependent),
                    reason: stored.reason, changedCitation: stored.changedCitation
                )
                return Row(source: stored.sourceID, proposal: proposal)
            }
            return (items, report.scannedDocuments.intersection(input).count, report.trackedArchives, report.missingEvidenceIndex, report.silencedReposts, report.incomplete)
        }
        do {
            let (items,scanned,count,missing,silenced,incomplete) = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: { task.cancel() }
            guard !Task.isCancelled, run == epoch, workspace.local?.location == location, workspace.local?.generation == generation, excluded == hidden else { return }
            rows = items.sorted { $0.proposal.changedCitation && !$1.proposal.changedCitation }
            if count == 0 && missing == 0 {
                message = ""
            } else if items.isEmpty && missing == 0 && !incomplete {
                message = "已自动核对最近收录，暂无影响现有判断的新证据" + (silenced > 0 ? "（已静默归并 \(silenced) 篇同源转载）" : "")
            } else {
                message = "核对 \(scanned)/\(input.count) 篇最近收录、\(count) 份跟踪档案 · \(items.count) 项待复核"
                if silenced > 0 { message += " · 已归并 \(silenced) 篇同源转载" }
                if missing > 0 { message += " · \(missing) 份旧档案缺少证据索引" }
                if incomplete || input.count > scanned { message += " · 部分资料未覆盖，请检查来源与权限。" }
            }
        } catch {
            if !Task.isCancelled { message = "核对中断，请检查本机资料库和研究档案后重试。" }
        }
    }
}
