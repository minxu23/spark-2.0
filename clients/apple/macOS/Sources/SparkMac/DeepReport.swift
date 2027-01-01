import Foundation
import SparkCore
import SwiftUI

/// A separate approval for whole-body, multiple-call research. A quick report's one-call consent
/// must never authorize this route. No notes, original paths or chat history enter a request.
struct DeepReportScope: Equatable {
    let generation: UUID
    let selection: Set<String>
    let chapterLimit: Int
    let question: String
    let materials: [ReviewScope.Material]
    let targets: ReviewScope.Targets
    var references: [ResearchReference] = []
    var archive = false
    var vaultIDs = Set<String>()
    var assessments = [String:[Int:String]]()
    var policy: ResearchPipeline.ReviewPolicy = .baseline
    var parallelReading = false
    var parallelBatches = false
    var lightweightCards = false
    var retrieval: ResearchTrace.Selection?
    var tracking = false
    var branchReview: UUID?
    var parent: UUID?
    var critic: ModelConnection?
    var editor: ModelConnection?
    var standbyRole: ModelRole?
    var standby: ModelConnection?
    var primaries: [ModelConnection] { [route(.plan),route(.write),route(.review),route(.adjudicate)] }
    var usesCloud: Bool { targets.usesCloud || [critic,editor,standby].compactMap { $0 }.contains { $0.provider != .local } }
    func route(_ stage:ResearchPipeline.Stage) -> ModelConnection {
        switch stage {
        case .plan,.read: return targets.planner ?? targets.response
        case .challenge,.review,.recheck,.consistency,.crossCheck: return critic ?? targets.response
        case .adjudicate: return editor ?? targets.response
        default: return targets.response
        }
    }
    var canBatch: Bool {
        parallelBatches && tracking && standby == nil &&
            [route(.read),route(.write),route(.review)].allSatisfy { $0.provider == .router || $0.provider == .claude }
    }
    var canOverlap: Bool {
        parallelReading && tracking && standby == nil && primaries[0].description != primaries[2].description &&
            [primaries[0],primaries[2]].allSatisfy { $0.provider == .router || $0.provider == .claude }
    }
    var roles: String {
        "研究　\(route(.plan).description)\n写作　\(route(.write).description)\n审阅　\(route(.review).description)\n主编　\(route(.adjudicate).description)"
    }
    var configured: Bool {
        targets.isConfigured && !primaries.contains(where: { $0.description == standby?.description }) && [critic,editor,standby].compactMap { $0 }.allSatisfy {
            ReviewScope.Targets(planner:nil,response:$0).isConfigured
        }
    }

    var allowed: Bool {
        configured && (vaultIDs.isEmpty || (tracking && !usesCloud)) && !question.isEmpty && question.count <= 1600 &&
        !materials.isEmpty && Set(materials.map(\.id)).count == materials.count &&
        materials.allSatisfy { !$0.withheld && ($0.permission == .modelAllowed ||
            ($0.permission == .localOnly && !usesCloud)) }
    }

    @MainActor static func capture(_ workspace: Workspace, jobs: LibraryJobs, question: String,
                                   ids: [String], separateReviewer: Bool, chapterLimit: Int = 9, references: [ResearchReference] = [], archive: Bool = false, tracking: Bool = false, branchReview: UUID? = nil, parent: UUID? = nil, standbyRole: ModelRole? = nil, vaultIDs: Set<String> = [], assessments: [String:[Int:String]] = [:], retrieval: ResearchTrace.Selection? = nil, policy: ResearchPipeline.ReviewPolicy = .baseline, parallelReading:Bool = false, parallelBatches:Bool = false, lightweightCards:Bool = false) -> Self? {
        guard let library = workspace.local,
              (try? LibraryLocation(library.location.folder)) == library.location else { return nil }
        let index = Dictionary(workspace.articles.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        guard vaultIDs.isSubset(of:ids) else { return nil }
        let items = ids.compactMap { id -> Article? in
            guard vaultIDs.contains(id) else { return index[id] }
            guard jobs.organization.entries[id]?.folded != true else { return nil }
            return LocalLibrary.researchNote(id,at:library.location)
        }
        guard items.count == ids.count else { return nil }
        return Self(generation: library.generation, selection: workspace.selection, chapterLimit: chapterLimit, question: question,
                    materials: items.map { .init($0, localLibrary: true) },
                    targets: .init(planner: separateReviewer ? jobs.target(.planner) : nil,
                                   response: jobs.target(.report)), references:references, archive:archive, vaultIDs:vaultIDs, assessments:assessments.filter { vaultIDs.contains($0.key) }, policy:policy, parallelReading:parallelReading, parallelBatches:parallelBatches, lightweightCards:lightweightCards, retrieval:retrieval, tracking:tracking, branchReview:branchReview, parent:parent,
                    critic:separateReviewer ? jobs.target(.quality) : nil, editor:separateReviewer ? jobs.target(.answer) : nil,
                    standbyRole:standbyRole,standby:standbyRole.map { jobs.target($0) })
    }

    @MainActor func validate(_ workspace: Workspace, jobs: LibraryJobs) throws {
        try Task.checkCancellation()
        guard allowed, Self.capture(workspace, jobs: jobs, question: question, ids: materials.map(\.id),
                                    separateReviewer: targets.planner != nil, chapterLimit: chapterLimit, references:references, archive:archive, tracking:tracking, branchReview:branchReview, parent:parent, standbyRole:standbyRole, vaultIDs:vaultIDs, assessments:assessments, retrieval:retrieval, policy:policy, parallelReading:parallelReading, parallelBatches:parallelBatches, lightweightCards:lightweightCards) == self else {
            throw ResearchFailure("资料、权限、选材或模型已改变。任务已停止，请重新确认。")
        }
    }
}

@MainActor @Observable final class DeepReportSession {
    let scope: DeepReportScope
    var pipeline: ResearchPipeline?
    typealias Transport = @MainActor (ModelConnection, ResearchPipeline.Request) async throws -> String
    private let send: Transport
    private let storage: (LibraryLocation) throws -> URL

    init(_ scope: DeepReportScope, storage: @escaping (LibraryLocation) throws -> URL = ResearchFiles.folder,
         send: @escaping Transport = { try await $0.editorStep($1) }) {
        self.scope = scope
        self.storage = storage
        self.send = send
    }

    func generate(workspace: Workspace, jobs: LibraryJobs, limit: Int,
                  progress: @escaping ResearchPipeline.Progress) async throws -> String {
        try scope.validate(workspace, jobs: jobs)
        if pipeline == nil {
            let inputs = scope.materials.map { ResearchCorpus.Source(title: $0.title, paragraphs: $0.paragraphs, assessments: scope.assessments[$0.id] ?? [:]) } + scope.references.map(\.source)
            let build = Task.detached(priority: .userInitiated) { try ResearchCorpus(inputs) }
            let corpus = try await withTaskCancellationHandler { try await build.value } onCancel: { build.cancel() }
            pipeline = ResearchPipeline(question: scope.question, corpus: corpus, limit: limit, chapterLimit: scope.chapterLimit, tracking:scope.tracking,policy:scope.policy)
        }
        guard let pipeline else { throw LibraryIssue.changed }
        pipeline.setLimit(limit)
        let channels = scope.primaries + [scope.standby].compactMap { $0 }
        let team = ResearchPipeline.Team(research:channels[0].description,author:channels[1].description,
                                         critic:channels[2].description,editor:channels[3].description,reserve:scope.standby?.description)
        let folder = try scope.archive ? workspace.local.map { try storage($0.location).appendingPathComponent("Progress",isDirectory:true) } : nil
        let ids = scope.materials.map(\.id) + scope.references.map(\.id)
        let identity = try JSONEncoder().encode(ids).base64EncodedString()
        var previous: ResearchArchive?
        if scope.tracking, scope.branchReview == nil, let parent = scope.parent, let folder {
            let records = try ResearchArchive.load(in:folder.deletingLastPathComponent())
            if let old = records.first(where:{ $0.id == parent }), let inputs = old.inputs,
               inputs.tracking == true, scope.materials.map(\.id).starts(with:inputs.ids),
               inputs.references == scope.references {
                previous = old
            }
        }
        // Both inputs are independent. Keep local and custom transports serial.
        let overlap = scope.canOverlap
        let report: ResearchPipeline.Report
        if scope.lightweightCards && scope.tracking {
            report = try await pipeline.runTopicCards(maxCards: 8, ask: { request in
                try self.scope.validate(workspace, jobs: jobs)
                let answer = try await self.send(channels[request.stage == .read ? 0 : 1], request)
                try self.scope.validate(workspace, jobs: jobs)
                return answer
            }, progress: progress)
        } else {
            report = try await pipeline.runTeam(team,directory:folder,identity:identity,updating:previous,sourceIDs:ids,
                                                parallelReading:overlap,parallelBatches:scope.canBatch,send: { name,request in
                try self.scope.validate(workspace, jobs: jobs)
                guard let target = channels.first(where: { $0.description == name }) else { throw LibraryIssue.changed }
                let answer = try await self.send(target,request)
                try self.scope.validate(workspace, jobs: jobs)
                return answer
            }, progress: progress)
        }
        try scope.validate(workspace, jobs: jobs)
        let index = report.citedSources.sorted().map { i in
            if i > scope.materials.count {
                let ref = scope.references[i - scope.materials.count - 1]
                return "- 资料\(i)　\(ref.title)　\(ref.url.absoluteString)"
            }
            let m = scope.materials[i - 1]
            return "- 资料\(i)　\(m.title)"
        }
        let method = "调用 \(pipeline.calls) 次，使用已确认的本机资料及 \(scope.references.count) 篇外部摘要。"
        let references = "\n\n## 引用资料\n\n" + index.joined(separator: "\n")
        let externalLinks = scope.references.enumerated().filter { report.citedSources.contains(scope.materials.count + $0.offset + 1) }
            .map { "- "+$0.element.title+"　"+$0.element.url.absoluteString }
        let links = externalLinks.isEmpty ? "" : "\n\n## 外部资料\n\n"+externalLinks.joined(separator:"\n")
        let result = report.markdown + (report.notebook == nil ? references+"\n\n"+method : links)
        let notes = report.notebook.map { $0+references+"\n\n"+method }
        if scope.archive, let location = workspace.local?.location {
            let base = Set(scope.materials.map { ResearchArchive.fingerprint($0.id,$0.paragraphs) })
            let inputs = ResearchArchive.Inputs(ids:scope.materials.map(\.id),references:scope.references,
                chapters:scope.chapterLimit,separate:scope.targets.planner != nil,parent:scope.parent,tracking:scope.tracking,branchReview:scope.branchReview,localOnlyIDs:scope.vaultIDs)
            let evidence = try ResearchEvidence(
                corpus:pipeline.corpus,
                sources:scope.materials.map(\.evidenceSource) + scope.references.map {
                    ResearchEvidence.Source(id:$0.id, carrier:nil, paragraphs:$0.source.paragraphs, external:true)
                }, claims:report.claims, versions:report.versions)
            var archive = ResearchArchive(question:scope.question,markdown:result,claims:report.claims,baseline:base,notebook:notes,inputs:inputs,versions:report.versions,evidence:evidence)
            if let previous { archive.inheritReviews(from:[previous]) }
            archive.trace = pipeline.trace
            archive.trace?.selection = scope.retrieval
            archive.trace?.selection?.finalize(scope.materials.map(\.id),limit:limit,calls:pipeline.calls)
            try archive.save(in:storage(location))
        }
        try pipeline.discardCheckpoint()
        jobs.review.lastVersions = report.versions
        jobs.review.lastDelivery = result
        jobs.review.lastBrainScope = scope
        jobs.review.lastNotebook = notes
        return result
    }
}

struct DeepReportSheet: View {
    let workspace: Workspace
    let jobs: LibraryJobs
    let start: (DeepReportScope, Int) -> Void
    @Environment(\.dismiss) private var dismiss
    private let branchReview: UUID?
    private let parent: UUID?
    private let missing: Int
    private let initialIDs: Set<String>
    private let orderedBase: [String]
    @State private var tracking: Bool
    @State private var question: String
    @State private var chosen: Set<String>
    @State private var standbyRole: ModelRole?
    @State private var separate: Bool
    @State private var limit: Int
    @State private var chapterLimit: Int
    @State private var external = false
    @State private var references: [ResearchReference] = []
    @State private var picker = false
    @State private var archive = false
    @State private var wholeVault = false
    @State private var followup = false
    @State private var questionRoutes = false
    @State private var sectionRoutes = false
    @State private var parallelReading = false
    @State private var parallelBatches = false
    @State private var lightweightCards = false
    @State private var reviewPolicy = ResearchPipeline.ReviewPolicy.baseline
    @State private var retrievalIndex: ResearchIndex?
    @State private var scanCoverage: TopicSearch.Coverage?
    @State private var searchTask: Task<Void, Never>?
    @State private var earlyPlan: [String] = []
    @State private var earlyPicks: [ResearchRetrieval.Record] = []
    @State private var evidence = [String:String]()
    @State private var suggestedCount = 0
    @State private var gapQuestions = [String]()
    @State private var searchSummary = ""
    @State private var frame = ResearchDialogue()
    @State private var framing = false
    @State private var retrieval: ResearchTrace.Selection?
    @State private var assessmentQuery = ""
    @State private var assessments = [String:[Int:String]]()
    @State private var vaultMatches = [Article]()
    @State private var suggestions: [String] = []
    @State private var searching = false
    @State private var searched = false
    @State private var error = ""
    @State private var approval: DeepReportScope?

    init(workspace: Workspace, jobs: LibraryJobs, question: String, revision: ResearchRevision? = nil, start: @escaping (DeepReportScope, Int) -> Void) {
        self.workspace = workspace
        self.jobs = jobs
        self.start = start
        let update = revision.flatMap { $0.generation == workspace.local?.generation ? $0 : nil }
        let saved = jobs.review.deepSession.flatMap { update == nil && $0.scope.generation == workspace.local?.generation ? $0 : nil }
        let prior = saved?.scope
        branchReview = update?.branchReview ?? prior?.branchReview
        parent = update?.parent ?? prior?.parent
        missing = update?.missing ?? 0
        _tracking = State(initialValue:update?.tracking ?? prior?.tracking ?? true)
        _question = State(initialValue: update?.question ?? prior?.question ?? question)
        let ids = update?.ids ?? prior.map { Set($0.materials.map(\.id)) } ?? workspace.selection
        initialIDs = ids
        orderedBase = update?.orderedIDs ?? []
        _chosen = State(initialValue:ids)
        _reviewPolicy = State(initialValue:prior?.policy ?? ((update?.tracking ?? true) ? .atomic : .baseline))
        _parallelBatches = State(initialValue:prior?.parallelBatches ?? false)
        _parallelReading = State(initialValue:prior?.parallelReading ?? false)
        _retrieval = State(initialValue:prior?.retrieval)
        if let prior, !prior.vaultIDs.isEmpty || prior.retrieval != nil || !prior.assessments.isEmpty, let location = workspace.local?.location {
            _wholeVault = State(initialValue:true)
            _sectionRoutes = State(initialValue:prior.retrieval?.sectionRoutes == true)
            _questionRoutes = State(initialValue:prior.retrieval?.questionRoutes == true)
            _followup = State(initialValue:prior.retrieval != nil || !prior.assessments.isEmpty)
            _assessments = State(initialValue:prior.assessments)
            _assessmentQuery = State(initialValue:prior.question)
            _vaultMatches = State(initialValue:prior.vaultIDs.compactMap { LocalLibrary.researchNote($0,at:location) })
        }
        _standbyRole = State(initialValue:prior?.standbyRole)
        _separate = State(initialValue:update?.separate ?? (prior?.targets.planner != nil))
        let refs = update?.references ?? prior?.references ?? []
        _references = State(initialValue:refs)
        _external = State(initialValue:!refs.isEmpty)
        _archive = State(initialValue:update != nil || prior?.archive == true)
        _chapterLimit = State(initialValue: update?.chapterLimit ?? prior?.chapterLimit ?? 9)
        _limit = State(initialValue: saved?.pipeline?.limit ?? 48)
    }

    private var available: [Article] {
        let ids = initialIDs.union(suggestions).union(chosen)
        let rank = Dictionary(suggestions.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith:min)
        let raw = Set(vaultMatches.map(\.id))
        let items = workspace.articles.filter { !raw.contains($0.id) } + vaultMatches
        return items.filter { ids.contains($0.id) }.sorted { (rank[$0.id] ?? Int.max) < (rank[$1.id] ?? Int.max) }
    }

    private func recommend() {
        let query = question.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        let hidden = Set(jobs.organization.entries.compactMap { $0.value.folded ? $0.key : nil })
        let denied = Set(workspace.articles.filter {
            ReviewPermission.forArticle($0, localLibrary: true) != .modelAllowed || ResearchInspection.access($0) != .normal
        }.map(\.id))
        let pool = workspace.articles.filter {
            $0.kind != "报告" && !hidden.contains($0.id) && ReviewPermission.forArticle($0, localLibrary: true) == .modelAllowed
        }
        searching = true
        earlyPlan = []; earlyPicks = []
        error = ""
        let topic = tracking, full = tracking && wholeVault
        let library = workspace.local
        let expand = full && followup
        let titles = questionRoutes, sections = sectionRoutes, directed = reviewPolicy == .directed
        let target = jobs.target(.report)
        let counter = separate ? jobs.target(.quality) : target
        searchTask = Task {
            defer { searching = false; earlyPlan = []; earlyPicks = [] }
            var notes = [String:String](), questions = [String]()
            var summary = "", labels = [String:[Int:String]]()
            var windows = [String:[ResearchIndex.Passage]]()
            let matches: [Article], count: Int
            var nextIndex: ResearchIndex?
            var trace: ResearchTrace.Selection?
            var coverage: TopicSearch.Coverage?
            do {
                if topic {
                    if expand && [target,counter].contains(where: { $0.provider != .local || $0.model.isEmpty }) {
                        error = "自动补查须使用本机报告模型。分工时，审阅模型也须在本机运行。"
                        return
                    }
                    let candidates: [Article]
                    if full {
                        guard let library else { throw LibraryIssue.unavailable }
                        let snapshot = try await ResearchIndex.vaultSnapshot(library.location, excluding:hidden)
                        candidates = snapshot.items
                        coverage = snapshot.coverage
                    } else {
                        candidates = pool
                    }
                    let index = try await ResearchIndex.build(candidates, previous:retrievalIndex, inspection:coverage?.inspection ?? .init())
                    nextIndex = index
                    var hybridBoost = [Article]()
                    if let library, let dbFolder = try? ResearchFiles.folder(library.location) {
                        let persistent = BrainPersistentIndex(folder: dbFolder)
                        let usable = index.persistentCandidates.filter { !denied.contains($0.id) }
                        let excluded = Set(candidates.map(\.id)).subtracting(usable.map(\.id))
                        if (try? await persistent.sync(articles: usable, hidden: hidden.union(excluded).union(denied),
                                                      mode: coverage == nil ? .delta : .snapshot)) != nil,
                           let hits = try? await persistent.hybridSearch(query, limit: 12) {
                            let byID = Dictionary(usable.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                            hybridBoost = hits.compactMap { byID[$0.docID] }
                        }
                    }
                    let result: ResearchRetrieval.Selection
                    if expand {
                        let study = try await ResearchRetrieval.investigate(query, index:index, coordinator:{ prompt, context in
                            try await LocalTasks.ask(prompt,context:context,model:target.model,reportOutput:6144)
                        }, critic:{ prompt, context in
                            try await LocalTasks.ask(prompt,context:context,model:counter.model,reportOutput:4096)
                        },questionRoutes:titles,sectionRoutes:sections,directed:directed,previewSelection:{ plan, rows in
                            guard !Task.isCancelled, tracking && wholeVault && followup, questionRoutes == titles, sectionRoutes == sections,
                                  query == question.trimmingCharacters(in:.whitespacesAndNewlines),
                                  library?.generation == workspace.local?.generation,
                                  hidden == Set(jobs.organization.entries.compactMap { $0.value.folded ? $0.key : nil }) else { return }
                            earlyPlan = plan.map(\.question)
                            earlyPicks = rows
                        })
                        summary = study.summary + (titles ? " · 含分题标题检索" : "")
                        trace = .init(rounds:study.rounds.map { round in
                            .init(route:round.path, lanes:round.routes ?? [], displayed:round.candidates,
                                  proposed:round.nominated ?? [], open:round.missing)
                        }, questions:study.plan.map(\.question), selected:study.records.map(\.hit.article.id), stop:study.stop)
                        trace?.questionRoutes = titles
                        trace?.sectionRoutes = sections
                        if sections { summary += " · 含分节定位" }
                        trace?.counterQuestions = study.rounds.dropFirst().flatMap { $0.questions.map(\.question) }
                        trace?.scanned = coverage?.scanned ?? candidates.count
                        trace?.unreadable = coverage?.unreadable
                        trace?.indexed = index.stats.documents
                        trace?.roundsAllowed = 4
                        result = study.selection
                        for row in study.records {
                            let id = row.hit.article.id
                            windows[id] = row.windows
                            let p = row.hit.passage
                            if p.offset == 0 {
                                let grade = row.assessment.origin.rawValue + " · " + row.assessment.direction.rawValue
                                labels[id] = [p.section:"命中第\(p.section)至\(p.endSection)段，" + grade]
                            }
                        }
                    } else {
                        result = try await ResearchRetrieval.select(query, index:index, limit:12)
                    }
                    questions = (result.plan + result.checks).map(\.question)
                    let baseMatches = result.suggestions.map(\.article)
                    let baseIDs = Set(baseMatches.map(\.id))
                    matches = baseMatches + hybridBoost.filter { !baseIDs.contains($0.id) }
                    count = result.selected.count
                    for (n,hit) in result.suggestions.enumerated() {
                        let excerpts = (windows[hit.article.id] ?? [hit.passage]).map { p in
                            let label = p.section == p.endSection ? "第\(p.section)段" : "第\(p.section)至\(p.endSection)段"
                            let offset = p.offset == 0 ? "" : "，第\(p.offset+1)字起"
                            return label + offset + "　" + p.text
                        }
                        let reason = n < result.decisions.count ? "模型初判 · \(result.decisions[n].type)　\(result.decisions[n].reason)\n" : ""
                        let metadata = index.catalog.records[hit.article.id].map { entry in
                            [entry.format, entry.subject, entry.statusDetail]
                                .compactMap { $0 }.joined(separator:" · ") + "\n"
                        } ?? ""
                        notes[hit.article.id] = metadata + reason + excerpts.joined(separator:"\n\n")
                    }
                } else {
                    matches = await LocalTasks.evidence(query,items:pool,limit:pool.count)
                    count = min(5,matches.count)
                }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
                return
            }
            guard !Task.isCancelled, full == (tracking && wholeVault), expand == (full && followup), titles == questionRoutes, sections == sectionRoutes,
                  library?.generation == workspace.local?.generation, topic == tracking,
                  hidden == Set(jobs.organization.entries.compactMap { $0.value.folded ? $0.key : nil }),
                  query == question.trimmingCharacters(in:.whitespacesAndNewlines) else { return }
            retrievalIndex = nextIndex
            scanCoverage = coverage
            suggestedCount = count
            evidence = notes
            gapQuestions = questions
            searchSummary = summary
            retrieval = trace
            assessments = labels
            assessmentQuery = query
            let current = Set(matches.map(\.id))
            let retained = vaultMatches.filter { chosen.contains($0.id) && !current.contains($0.id) }
            vaultMatches = full ? matches + retained : []
            suggestions = matches.map(\.id)
            if chosen.isEmpty { chosen = Set(suggestions.prefix(count)) }
            searched = true
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(branchReview != nil ? "新建研究分支" : parent != nil ? "更新研究" : (jobs.review.deepSession == nil ? (tracking ? "新建研究主题" : "项目问题") : "继续研究")).font(.title2.bold())
            if tracking && !archive && approval == nil {
                Text("如需跟踪新文章和校准判断，请勾选下方的本机保存。").font(.callout).foregroundStyle(.secondary)
            }
            if missing > 0 { Text("有 \(missing) 份历史材料已改变或无法找到，请核对当前选材。").foregroundStyle(.orange) }
            if let approval {
                confirmation(approval)
            } else {
                Picker("研究方式",selection:$tracking) {
                    Text("研究主题 · 追踪证据").tag(true)
                    Text("项目问题 · 比较方案").tag(false)
                }.pickerStyle(.segmented)
                TextField(tracking ? "研究主题、边界与待验证假设" : "要解决的问题、候选方案与决策标准", text: $question, axis: .vertical)
                    .lineLimit(2...6).textFieldStyle(.roundedBorder)
                if tracking {
                    if parent == nil, jobs.review.deepSession == nil {
                        HStack {
                            Toggle("深度澄清",isOn:$frame.clarify)
                            Toggle("思辨模式",isOn:$frame.debate)
                        }
                    }
                    Toggle("检索整个资料库目录（含同级笔记，仅用本机模型）",isOn:$wholeVault)
                        .disabled(searching)
                }
                if tracking && wholeVault {
                    Toggle("本机模型分解主题、独立查找反证并补查原文",isOn:$followup).disabled(searching)
                    if followup {
                        Toggle("按章节补查基线和反例（实验）",isOn:$sectionRoutes)
                            .disabled(searching)
                            .help("在同篇长文中查找相应小节，仍以原段作为证据。")
                        Toggle("按分解问题补搜中英文标题（实验）",isOn:$questionRoutes)
                            .disabled(searching)
                            .help("用各问题的检索词补查文章标题。最终选材仍须核对原段。")
                    }
                    if let index = retrievalIndex, let scan = scanCoverage, !searching {
                        HStack(spacing: 8) {
                            Text("上次检索 · 正文 \(index.stats.documents) 篇 · 导航 \(index.guideCount) 页")
                                .foregroundStyle(.secondary)
                            if !index.catalog.questions.isEmpty {
                                Text("需确认 \(index.catalog.questions.count) 项").foregroundStyle(.orange)
                                    .help(index.catalog.questions.map { question in
                                        question.reason.rawValue + " · " + question.ids.map { ($0 as NSString).lastPathComponent }.joined(separator:"、")
                                    }.joined(separator:"\n"))
                            }
                            if index.catalog.partialCount > 0 {
                                Text("\(index.catalog.partialCount) 份部分可读").foregroundStyle(.orange)
                            }
                            if index.catalog.blockedCount > 0 {
                                Text("\(index.catalog.blockedCount) 份暂缓引用").foregroundStyle(.secondary)
                            }
                            if scan.unreadable > 0 {
                                Text("\(scan.unreadable) 份未读入").foregroundStyle(.orange)
                            }
                        }.font(.caption)
                        .help("扫描 \(scan.scanned) 份 Markdown，建立 \(index.stats.passages) 个检索片段。权限排除、历史报告等不计入未读入。导航只辅助定位，附件不单独建立全文索引。")
                    }
                    if !gapQuestions.isEmpty {
                        Text("分解与补查 \(gapQuestions.count) 个问题，建议 \(suggestedCount) 篇").font(.caption)
                            .help(gapQuestions.enumerated().map { "Q\($0.offset+1) \($0.element)" }.joined(separator:"\n"))
                        Text(searchSummary).font(.caption).foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Text("选材 \(chosen.count) 篇").font(.headline)
                    Spacer()
                    if searching { ProgressView().controlSize(.small) }
                    Button("在本机找相关资料") { recommend() }.disabled(searching || question.isEmpty)
                    if !suggestions.isEmpty {
                        Button("加入全部 \(suggestions.count) 篇") { chosen.formUnion(suggestions) }
                    }
                }
                if searching && !earlyPlan.isEmpty {
                    DisclosureGroup("研究分题 · \(earlyPlan.count) 个问题，初选 \(earlyPicks.count) 篇") {
                        ForEach(earlyPlan.indices,id:\.self) { i in Text(verbatim:earlyPlan[i]) }
                        ForEach(earlyPicks.indices,id:\.self) { i in
                            let row = earlyPicks[i]
                            DisclosureGroup(row.hit.article.title) {
                                Text(verbatim:row.assessment.reason).font(.callout)
                                Text(verbatim:row.hit.passage.text).textSelection(.enabled)
                            }
                        }
                    }.font(.callout)
                }
                if searched && suggestions.isEmpty { Text("没有找到相关正文，请调整关键词。").foregroundStyle(.secondary) }
                if !suggestions.isEmpty {
                    Text(tracking ? "建议 \(suggestedCount) 篇，展开查看命中原文。保留已选资料，确认前可调整。" : "按相关性推荐，空选时预选前 5 篇。确认前可调整。").font(.caption).foregroundStyle(.secondary)
                }
                List(available) { item in
                    let toggle = Toggle(item.title, isOn: Binding(
                        get: { chosen.contains(item.id) },
                        set: { value in
                            if value { chosen.insert(item.id) } else { chosen.remove(item.id) }
                        }))
                    if let detail = evidence[item.id] {
                        DisclosureGroup { Text(detail).font(.callout).textSelection(.enabled) } label: { toggle }
                    } else { toggle }
                }
                HStack {
                    Toggle("同时使用外部资料",isOn:$external)
                    if external {
                        Button("查找论文 · 已选 \(references.count) 篇") { picker = true }
                    }
                }
                if tracking {
                    Toggle("快速立项（2–3 次调用生成 5–10 条可跟踪判断卡）", isOn: $lightweightCards)
                    Picker("研究审阅",selection:$reviewPolicy) {
                        Text("原子证据与分级交付（推荐）").tag(ResearchPipeline.ReviewPolicy.atomic)
                        Text("收敛分型审阅").tag(ResearchPipeline.ReviewPolicy.convergent)
                        Text("常规审阅").tag(ResearchPipeline.ReviewPolicy.baseline)
                        Text("分类型审阅与增量复核（实验）").tag(ResearchPipeline.ReviewPolicy.directed)
                        Text("加查逐条命题").tag(ResearchPipeline.ReviewPolicy.propositions)
                        Text("联合证据与独立反证（实验）").tag(ResearchPipeline.ReviewPolicy.evidenceSetsWithCounter)
                        Text("联合证据核查（实验）").tag(ResearchPipeline.ReviewPolicy.evidenceSets)
                        Text("分批核查命题（实验）").tag(ResearchPipeline.ReviewPolicy.groupedPropositions)
                        Text("加查反证").tag(ResearchPipeline.ReviewPolicy.counter)
                        Text("逐条命题与反证").tag(ResearchPipeline.ReviewPolicy.combined)
                        Text("分批核查命题与反证（实验）").tag(ResearchPipeline.ReviewPolicy.groupedCombined)
                    }
                    if reviewPolicy == .atomic {
                        Text("先提取句子级原子证据卡与盲读反证卡，写作分离观测与推论，单轮核查后按置信度分级交付，不再删段或循环退修。").font(.caption).foregroundStyle(.secondary)
                    } else if reviewPolicy == .convergent {
                        Text("允许按句编号对齐与自动裁剪未用引文，同模型团队最多 1 轮退修，降低无限返工。").font(.caption).foregroundStyle(.secondary)
                    } else if reviewPolicy == .directed {
                        Text("按事实、观点和假设分别核查，联动复核受改动影响的结论。全库补查时先确定研究方向。").font(.caption).foregroundStyle(.secondary)
                    } else if reviewPolicy == .evidenceSets || reviewPolicy == .evidenceSetsWithCounter {
                        Text("逐句核对联合引文，检查移除同源材料后还有哪些依据。原文不匹配将补核。").font(.caption)
                    } else if reviewPolicy == .groupedCombined {
                        Text("保留独立反证，逐句核对各自引文，每批最多 4 项。").font(.caption).foregroundStyle(.secondary)
                    } else if reviewPolicy == .groupedPropositions {
                        Text("每批最多 4 条判断。各条分别核对引文，漏项只补查缺失的分句。").font(.caption).foregroundStyle(.secondary)
                    } else if reviewPolicy != .baseline {
                        Text("加查会增加调用次数，仍受本次总上限约束。").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Toggle("本机保存断点、交付稿、研究底稿及原文引句",isOn:$archive)
                Toggle("按角色分配模型（规划、报告、质量、问答）", isOn: $separate)
                if separate {
                    Text("研究　\(jobs.target(.planner).description)　写作　\(jobs.target(.report).description)\n审阅　\(jobs.target(.quality).description)　主编　\(jobs.target(.answer).description)").font(.callout)
                } else { Text("各角色独立请求　"+jobs.target(.report).description) }
                Picker("额度不足或服务暂不可用时",selection:$standbyRole) {
                    Text("暂停并保留进度").tag(nil as ModelRole?)
                    ForEach([ModelRole.summary,.translation,.episode],id:\.self) { role in
                        Text("改用"+role.title+" · "+jobs.target(role).description).tag(Optional(role))
                    }
                }
                if tracking && separate {
                    Toggle("研究员和审阅人同时精读", isOn:$parallelReading)
                        .disabled(standbyRole != nil)
                    if parallelReading {
                        Text("仅在使用两个不同的 OpenRouter 或 Claude 模型且未设置备用时生效。各自读取原段，互不查看对方笔记。").font(.caption)
                    }
                }
                if tracking {
                    Toggle("并行选段、分章写作与审阅（实验）", isOn:$parallelBatches)
                        .disabled(standbyRole != nil)
                    if parallelBatches {
                        Text("独立批次最多同时发出两次请求。仅适用于未设置备用的 OpenRouter 或 Claude 云端配置。有异议分派的章节依次处理。").font(.caption)
                    }
                }
                Stepper("最多 \(chapterLimit) 章，按问题复杂度分配", value: $chapterLimit, in: 2...9)
                Stepper("最多调用 \(limit) 次（含修订与重试）", value: $limit, in: 8...512, step: 8)
                if let saved = jobs.review.deepSession, let pipeline = saved.pipeline, pipeline.calls >= limit {
                    Text("已用 \(pipeline.calls) 次。请提高总上限后继续，已完成的步骤会复用。").foregroundStyle(.orange)
                } else if let saved = jobs.review.deepSession {
                    Text("上次已用 \(saved.pipeline?.calls ?? 0) 次。资料、问题和模型不变时可继续，修改后重新研究。")
                }
                if chapterLimit >= 7 && limit < 80 {
                    Button("长报告可能需要多轮退修 · 将总上限调至 80 次") { limit = 80 }.font(.callout)
                }
                HStack {
                    Button("取消") { dismiss() }
                    Spacer()
                    Button("核对研究范围") {
                        if tracking, parent == nil, jobs.review.deepSession == nil,
                           frame.clarify || frame.debate, workspace.local != nil {
                            if frame.question != question || frame.step == .writing {
                                var fresh = ResearchDialogue()
                                fresh.clarify = frame.clarify; fresh.debate = frame.debate
                                fresh.question = question
                                frame = fresh
                            }
                            if frame.step == .outline { frame.advance() }
                            framing = true
                        } else { preview() }
                    }
                        .disabled(chosen.isEmpty || searching || question.isEmpty)
                        .buttonStyle(.borderedProminent)
                }
            }
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
        }.padding(24).frame(width: 640, height: 710)
        .onChange(of:[tracking,wholeVault,followup,questionRoutes,sectionRoutes,reviewPolicy == .directed]) { _,_ in
            searchTask?.cancel()
            retrieval = nil
            retrievalIndex = nil
            scanCoverage = nil
            evidence = [:]
            suggestedCount = 0
            gapQuestions = []
            searchSummary = ""
            assessments = [:]
            chosen.subtract(vaultMatches.map(\.id))
            chosen.formIntersection(initialIDs)
            suggestions = []
            vaultMatches = []
            searched = false
        }
        .onChange(of:question) { _,_ in
            if searching { searchTask?.cancel(); earlyPlan = []; earlyPicks = [] }
        }
        .onDisappear { searchTask?.cancel() }
        .sheet(isPresented:$framing) {
            if let library = workspace.local {
                BrainFraming(workspace:workspace,jobs:jobs,library:library.location,frame:$frame) {
                    if assessmentQuery == question.trimmingCharacters(in:.whitespacesAndNewlines), question != frame.brief {
                        retrieval?.refinedAfterSelection = true
                        assessmentQuery = frame.brief.trimmingCharacters(in:.whitespacesAndNewlines)
                        assessments = [:]
                    }
                    question = frame.brief
                    frame = ResearchDialogue()
                    framing = false
                    preview()
                }
            }
        }
        .sheet(isPresented:$picker) { ReferencePicker(chosen:$references,target:jobs.target(.report)) }
    }

    private func preview() {
        error = ""
        if external && references.isEmpty { error = "请先查找并选择外部资料，或关闭外部资料开关。"; return }
        let availableIDs = Set(available.map(\.id))
        let previous = jobs.review.deepSession?.scope.materials.map(\.id) ?? []
        // Keep checkpoint identity independent of search ranking and library sort order.
        let approved = chosen.intersection(availableIDs)
        let retained = orderedBase.filter { approved.contains($0) }
        let ids = Set(previous) == approved && !previous.isEmpty ? previous : retained + approved.subtracting(retained).sorted()
        let raw = vaultMatches.filter { chosen.contains($0.id) }
        guard ids.count == chosen.count,
              let scope = DeepReportScope.capture(workspace, jobs: jobs,
                question: question.trimmingCharacters(in: .whitespacesAndNewlines), ids: ids, separateReviewer: separate, chapterLimit: chapterLimit, references:external ? references : [], archive:archive, tracking:tracking, branchReview:branchReview, parent:parent, standbyRole:standbyRole, vaultIDs:Set(raw.map(\.id)),
                assessments:assessmentQuery == question.trimmingCharacters(in:.whitespacesAndNewlines) ? assessments : [:],
                retrieval:tracking && wholeVault && followup && assessmentQuery == question.trimmingCharacters(in:.whitespacesAndNewlines) ? retrieval : nil,
                policy:tracking ? reviewPolicy : .baseline, parallelReading:tracking && separate && parallelReading, parallelBatches:tracking && parallelBatches, lightweightCards:tracking && lightweightCards)
        else { error = "请在本机资料库中重新选材。"; return }
        if !raw.isEmpty {
            guard !scope.usesCloud else { error = "整库检索的原文仅可交给本机模型。请检查各角色和备用模型。"; return }
            let current = Set(scope.materials.map(\.id))
            guard raw.allSatisfy({ current.contains($0.id) && scope.materials.contains(ReviewScope.Material($0,localLibrary:true)) }) else {
                error = "原文已变化，请重新检索。"; return
            }
        }
        if let spare = scope.standby, scope.primaries.contains(spare) { error = "备用模型须与四个主模型不同。"; return }
        guard scope.configured else { error = "请先配置报告与审阅模型。"; return }
        guard scope.allowed else { error = "请检查资料权限和问题长度（1 至 1,600 字）。"; return }
        if let saved = jobs.review.deepSession, saved.scope == scope, let pipeline = saved.pipeline, pipeline.calls >= limit {
            error = "已用完调用预算，请先提高总上限。"
            return
        }
        approval = scope
    }

    @ViewBuilder private func confirmation(_ scope: DeepReportScope) -> some View {
        let remote = scope.usesCloud
        ScrollView { Text(scope.question).frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 84)
        Text(scope.tracking ? "研究主题 · 追踪证据与假设" : "项目问题 · 比较方案与条件").font(.callout)
        Text(remote ? "云端多次调用，可能计费" : "仅使用本机模型").font(.headline)
        Text(scope.roles)
        if scope.tracking && scope.route(.write).description == scope.route(.review).description &&
            scope.route(.adjudicate).description != scope.route(.write).description {
            Text("写作与审阅使用同一模型，主编将另行核对通过的判断和引文，计入调用次数。").font(.callout)
        } else if Set(scope.primaries.map(\.description)).count < 4 {
            Text("部分角色使用同一模型。若需独立审阅，请在模型设置中为四个角色分别指定模型。").font(.callout)
        }
        if let spare = scope.standby {
            Text("备用　"+spare.description+"。仅接替一个角色，会接收该阶段的资料并计入总调用次数。")
        }
        if scope.archive { Text("中断时保存本机断点。重新确认相同问题、选材、章数和模型后自动续研。") }
        Text("本机 \(scope.materials.count) 篇，最多 \(scope.chapterLimit) 章、\(limit) 次调用。逐项审阅，主编可退回补查与改写，未通过只保留草稿。")
        if scope.tracking {
            Text("章节写完即可阅读。复核后可交付正式报告、能独立成立的阶段报告，或保留待核草稿。")
            if scope.parallelBatches { Text(scope.canBatch ? "可并行选段、分章和审阅，最多两路，逐次计入预算。" : "当前配置采用顺序选段、分章和审阅。") }
            if scope.parallelReading { Text(scope.canOverlap ? "两路精读同时进行，按实际调用计数。" : "当前模型配置采用顺序精读。") }
            if scope.parent != nil && scope.branchReview == nil {
                Text("更新时可复用原报告中仍有效的章节。模型将收到相关旧稿与本次授权的资料，原版保留。")
            }
        }
        Text(remote ? "所列模型会按阶段接收研究问题、标题、完整正文分片或原文引句、草稿及审阅意见。不会另附批注或历史对话。" :
             "在本机处理以下文章正文，不联网检索。")
        Text("外部摘要 \(scope.references.count) 篇 · " + (archive ? "保留本机档案" : "不留档"))
        List {
            ForEach(scope.references) { ref in Link(ref.title,destination:ref.url) }
            ForEach(scope.materials) { m in
            HStack { Text(m.title); Spacer(); Text("\(m.paragraphs.count) 段").foregroundStyle(.secondary) }
            }
        }
        HStack {
            Button("返回调整") { error = ""; approval = nil }
            Spacer()
            Button(remote ? "确认发送并研究" : "开始研究") {
                do {
                    try scope.validate(workspace, jobs: jobs)
                    dismiss()
                    start(scope, limit)
                } catch { self.error = error.localizedDescription }
            }.buttonStyle(.borderedProminent)
        }
    }
}

/// An archive is a starting selection only. The current library and model permissions
/// are checked again when the reader approves the new run.
struct ResearchRevision {
    let parent: UUID
    let branchReview: UUID?
    let generation: UUID
    let question: String
    let ids: Set<String>
    let orderedIDs: [String]
    let references: [ResearchReference]
    let chapterLimit: Int
    let separate: Bool
    let tracking: Bool
    let missing: Int

    init(_ note: ResearchArchive, library: LocalLibrary, branch: ResearchArchive.Review? = nil) {
        branchReview = branch?.id
        parent = note.id
        orderedIDs = note.inputs?.ids ?? []
        generation = library.generation
        if let idea = branch?.branch {
            question = idea.question+"\n待验证的方向："+idea.test
        } else {
            question = note.question
        }
        chapterLimit = note.inputs?.chapters ?? 9
        separate = note.inputs?.separate ?? false
        tracking = note.inputs?.tracking ?? false
        references = note.inputs?.references ?? []
        let original = Set(note.inputs?.ids ?? [])
        let reviewed = branch.map { Set([$0.source]) } ?? Set(note.reviews.map(\.source))
        var keys = note.baseline.union(reviewed)
        var selected = Set<String>()
        for article in library.articles where ReviewPermission.forArticle(article,localLibrary:true) == .modelAllowed {
            let key = ResearchArchive.fingerprint(article.id,article.sections)
            if keys.remove(key) != nil || original.contains(article.id) {
                selected.insert(article.id)
            }
        }
        ids = selected
        missing = keys.count
    }
}
