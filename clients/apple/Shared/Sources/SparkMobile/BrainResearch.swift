import Foundation
import Observation
import SparkCore

/// The transport can negotiate parameters or retry clipped replies by default.
/// For research, every transmission must be accounted for by the native engine.
private actor StudyRequest {
    var started = false
    func begin() throws {
        guard !started else { throw ResearchFailure("本次调用未完成，已阻止额外扣费请求。请检查模型设置。") }
        started = true
    }
}

extension Episodes {
    public var studyModelAvailable:Bool {
        #if SPARK_BRAIN_MODEL_PREVIEW
        true
        #else
        false
        #endif
    }

    private func sendOnce(_ prompt:String, output:Int, client:ModelClient) async throws -> String {
        guard studyModelAvailable else { throw ResearchFailure("未开启模型研究，可继续在本机查证。") }
        let budget = StudyRequest()
        let bounded = ModelClient(choice:client.choice,key:client.key) { request in
            try await budget.begin()
            return try await client.load(request)
        }
        return try await bounded.complete(prompt,limit:output)
    }

    public struct ReadingSample: Identifiable, Sendable, Equatable {
        public let id, title:String
        public let revision:Int
        public let paragraphs:[String]
        public var source:ResearchEvidence.Source { .init(id:id,carrier:nil,paragraphs:paragraphs) }
    }

    /// Search only the local article bodies. In particular do not prepend promptLines,
    /// which contain the reader's notes. The user previews each excerpt before sending.
    public func researchSamples(_ words:String) async throws -> [ReadingSample] {
        let terms = words.split { $0.isWhitespace || "，、,；。？！?".contains($0) }.map(String.init)
        let texts = try await library.studyTexts()
        let found = try await LibraryQuestions.search(texts,[:],terms,nil,originalsOnly:true)
        var result = [ReadingSample]()
        for item in found where !item.material.snippets.isEmpty {
            let id = item.source.path
            guard let text = texts.first(where:{ $0.id == id }),
                  let entry = try await library.entry(id),
                  entry.canStudy, entry.rev == text.rev, entry.title == text.title else { continue }
            result.append(.init(id:id,title:text.title,revision:text.rev,paragraphs:item.material.snippets))
        }
        return result
    }

    private func validate(_ selected:[ReadingSample], _ client:ModelClient) async throws {
        for sample in selected {
            try Task.checkCancellation()
            guard await readableSample(sample) else {
                throw ResearchFailure("资料已更新或不可用，请重新查证并选择原段。")
            }
        }
        try Task.checkCancellation()
        guard assistant.choice == client.choice, assistant.client?.key == client.key else {
            throw ResearchFailure("模型设置已变化，请检查模型后重新确认。")
        }
    }

    public func researchHistory() async throws -> [ResearchArchive] {
        let directory = library.root.appending(path:"Brain/Archives")
        let saved = try await Task.detached { try ResearchArchive.load(in:directory) }.value
        var readable = [ResearchArchive]()
        for report in saved where await readableReport(report) { readable.append(report) }
        return readable
    }

    public func readableSample(_ sample:ReadingSample) async -> Bool {
        guard let entry = try? await library.entry(sample.id) else { return false }
        return entry.canStudy && sample.revision == entry.rev && sample.title == entry.title
    }

    public func readableReport(_ report:ResearchArchive) async -> Bool {
        guard let inputs = report.inputs, let snippets = report.excerpts,
              let evidence = report.evidence, !inputs.ids.isEmpty,
              snippets.count == inputs.ids.count, evidence.sources.count == snippets.count else { return false }
        for (n,id) in inputs.ids.enumerated() {
            let sample = ReadingSample(id:id,title:snippets[n].title,revision:snippets[n].revision,paragraphs:snippets[n].paragraphs)
            guard sample.source == evidence.sources[n], await readableSample(sample) else { return false }
        }
        return true
    }

    public func researchFollowup(_ frame:ResearchDialogue, model:ModelChoice) async throws -> String {
        let client = try chosen()
        guard client.choice == model, [.debate,.clarify].contains(frame.step) else { throw ResearchFailure("请重新核对模型与研究阶段。") }
        let request = frame.step == .clarify ? "只追问一个最影响研究方向的定义、基线或测量问题。" :
            "提出最强的替代解释和一个有区分力的检验，直接向我发问，避免泛泛反对。"
        let answer = try await sendOnce(request+"仅讨论研究框架，不虚构事实。\n"+frame.brief+"\n我的补充\n"+frame.draft,output:800,client:client)
        try await validate([],client)
        return answer
    }

    /// Continuation links immutable archives. Neither an old report nor its approval becomes model input.
    public func sameTopic(_ id:UUID, question:String) async throws -> ResearchArchive {
        let directory = library.root.appending(path:"Brain/Archives")
        let history = try await Task.detached { try ResearchArchive.load(in:directory) }.value
        guard let prior = history.first(where:{ $0.id == id }), prior.inputs?.tracking == true,
              let topic = prior.question.split(separator:"\n").first, String(topic) == question,
              await readableReport(prior) else {
            throw ResearchFailure("上版问题、资料或权限已变化，请重新打开主题。")
        }
        try Task.checkCancellation()
        return prior
    }

    private func studyEngine(_ frame:ResearchDialogue, samples:[ReadingSample], model:ModelChoice, limit:Int, grouped:Bool,
                             joint:Bool, parent:UUID?, policy:ResearchPipeline.ReviewPolicy? = nil)
        throws -> (ResearchPipeline, ResearchPipeline.Team, String) {
        let corpus = try ResearchCorpus(samples.map { .init(title:$0.title,paragraphs:$0.paragraphs) })
        let resolved = policy ?? (joint ? .evidenceSetsWithCounter : (grouped ? .groupedCombined : .combined))
        let engine = ResearchPipeline(question:frame.brief,corpus:corpus,limit:limit,tracking:true,policy:resolved)
        let label = model.title
        let team = ResearchPipeline.Team(research:label,author:label,critic:label,editor:label)
        var identityParts = [label,model.base]+samples.map(\.id)+samples.map { String($0.revision) }
        if let policy { identityParts.append(policy.rawValue) }
        let identity = ResearchArchive.fingerprint("mobile",identityParts)
        let scope = parent.map { ResearchArchive.fingerprint("mobile-edition",[identity,$0.uuidString]) } ?? identity
        return (engine,team,scope)
    }

    /// Explicitly reselect the same passages after a restart. No permanent
    /// approval, plaintext source paths or credentials in a saved plan.
    public func previewStudy(_ frame:ResearchDialogue, samples:[ReadingSample], model:ModelChoice,
                             limit:Int, grouped:Bool, joint:Bool = false, parent:UUID? = nil,
                             policy:ResearchPipeline.ReviewPolicy? = nil) async throws -> StudyRun {
        let previous = study
        guard previous?.running != true, frame.step == .writing, !samples.isEmpty,
              Set(samples.map(\.id)).count == samples.count else { throw ResearchFailure("请先核对研究范围。") }
        let client = try chosen()
        guard client.choice == model else { throw ResearchFailure("模型已变化。") }
        try await validate(samples,client)
        if let parent { _ = try await sameTopic(parent,question:frame.question) }
        let (engine,team,key) = try studyEngine(frame,samples:samples,model:model,limit:limit,grouped:grouped,joint:joint,parent:parent,policy:policy)
        guard let stream = try await engine.readCheckpoint(team,directory:library.root.appending(path:"Brain/Checkpoints"),
                                                          identity:key,sourceIDs:samples.map(\.id)) else {
            throw ResearchFailure("没有与当前研究框架、原段和模型相符的断点。")
        }
        try await validate(samples,client)
        guard previous === study, study?.running != true else { throw ResearchFailure("任务已切换。") }
        if let previous, let key = stream.taskKey, previous.stream?.taskKey == key,
           previous.archiveID == nil {
            previous.stream = stream
            return previous
        }
        let run = StudyRun(frame,samples:samples,model:model,limit:limit,grouped:grouped,joint:joint,parent:parent,policy:policy,
                           id:stream.taskKey.flatMap(UUID.init(uuidString:)) ?? UUID())
        run.stream = stream
        study = run
        return run
    }

    public func researchReport(_ frame:ResearchDialogue, samples:[ReadingSample], model:ModelChoice, limit:Int,
                               grouped:Bool = false, joint:Bool = false, parent:UUID? = nil,
                               policy:ResearchPipeline.ReviewPolicy? = nil,
                               started:@MainActor (ResearchStream) -> Void = { _ in },
                               progress:@escaping ResearchPipeline.Progress) async throws -> ResearchArchive {
        let client = try chosen()
        guard frame.step == .writing, model == client.choice, !samples.isEmpty,
              Set(samples.map(\.id)).count == samples.count else { throw ResearchFailure("请核对研究范围、资料和模型后重试。") }
        try await validate(samples,client)
        if let parent { _ = try await sameTopic(parent,question:frame.question) }
        let (engine,team,identity) = try studyEngine(frame,samples:samples,model:model,limit:limit,grouped:grouped,joint:joint,parent:parent,policy:policy)
        started(engine.stream)
        let ids = samples.map(\.id)
        let report = try await engine.runTeam(team,directory:library.root.appending(path:"Brain/Checkpoints"),
            identity:identity,sourceIDs:ids,send:{ [self] _, request in
                try await validate(samples,client)
                let reply = try await sendOnce(request.prompt+"\n"+request.context,output:request.output,client:client)
                try await validate(samples,client)
                return reply
            },progress:progress)
        try await validate(samples,client)
        var previous:ResearchArchive?
        if let parent {
            previous = try await sameTopic(parent,question:frame.question)
            try await validate(samples,client)
        }
        let graph = try ResearchEvidence(corpus:engine.corpus,sources:samples.map(\.source),claims:report.claims, versions:report.versions)
        var archive = ResearchArchive(question:frame.brief,markdown:report.markdown,claims:report.claims,
            baseline:Set(samples.map { ResearchArchive.fingerprint($0.id,$0.paragraphs) }),notebook:report.notebook,
            inputs:.init(ids:ids,references:[],chapters:9,separate:false,parent:parent,tracking:true),
            versions:report.versions,evidence:graph)
        archive.excerpts = samples.map { .init(title:$0.title, revision:$0.revision, paragraphs:$0.paragraphs) }
        if let previous { archive.inheritReviews(from:[previous]) }
        archive.trace = engine.trace
        try Task.checkCancellation()
        let folder = library.root.appending(path:"Brain/Archives")
        if let task = report.versions?.taskKey,
           let saved = try ResearchArchive.load(in:folder).first(where: { $0.versions?.taskKey == task }) {
            try engine.discardCheckpoint()
            return saved
        }
        try archive.save(in:folder)
        try engine.discardCheckpoint()
        return archive
    }
}

extension LocalLibrary {
    func studyTexts() throws -> [LibraryText] {
        try all().filter { $0.canStudy }.map { LibraryText($0,in:folder($0.id)) }
    }
}

extension LocalLibrary.Entry {
    fileprivate var canStudy:Bool {
        !archived && page == nil && origin == nil &&
            !["报告","简报","随手记","笔记","保险箱"].contains(category)
    }
}

/// Explicit, local snapshots of the user's own plan. A snapshot contains no
/// selected articles, grants, credentials, cached model replies or document paths.
extension Episodes {
    public struct StudyFrame:Identifiable, Codable, Sendable {
        public let id:UUID
        public let created:Date
        public let dialogue:ResearchDialogue
    }

    public func saveStudyFrame(_ dialogue:ResearchDialogue) throws -> StudyFrame {
        guard !dialogue.question.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else {
            throw ResearchFailure("请先填写研究问题。")
        }
        let directory = library.root.appending(path:"Brain/Frames")
        if let same = try studyFrames().first(where:{ $0.dialogue == dialogue }) { return same }
        let frame = StudyFrame(id:UUID(),created:Date(),dialogue:dialogue)
        let data = try JSONEncoder().encode(frame)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let file = directory.appending(path:frame.id.uuidString+".json")
        #if os(macOS)
        // Native macOS volumes can reject iOS file-protection classes even for temp files.
        // Keep this directory owner-only and publish an owner-only file by atomic rename.
        let staging = directory.appending(path:UUID().uuidString+".pending")
        let fm = FileManager.default
        guard try directory.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink != true,
              fm.createFile(atPath:staging.path,contents:data,attributes:[.posixPermissions:0o600])
        else { throw ResearchFailure("无法保存本机研究框架。") }
        defer { if fm.fileExists(atPath:staging.path) { try? fm.removeItem(at:staging) } }
        try fm.moveItem(at:staging,to:file)
        #else
        try data.write(to: file, options: LocalLibrary.options)
        #endif
        return frame
    }

    public func studyFrames() throws -> [StudyFrame] {
        let directory = library.root.appending(path:"Brain/Frames")
        guard FileManager.default.fileExists(atPath:directory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at:directory,includingPropertiesForKeys:nil)
            .filter { $0.pathExtension == "json" }.map { file in
                try JSONDecoder().decode(StudyFrame.self,from:Data(contentsOf:file))
            }.sorted { $0.created > $1.created }
    }
}

/// Owned by the local library. Navigation never owns a running approval.
/// A paused job needs renewed confirmation even when every answer is cached.
@MainActor @Observable public final class StudyRun: Identifiable {
    public let id: UUID
    public let frame: ResearchDialogue
    public let samples: [Episodes.ReadingSample]
    public let model: ModelChoice
    public let grouped: Bool
    public let joint: Bool
    public let parent: UUID?
    public let policy: ResearchPipeline.ReviewPolicy?
    public private(set) var limit: Int
    public fileprivate(set) var stream: ResearchStream?
    public private(set) var progress = ""
    public private(set) var archiveID: UUID?
    public private(set) var running = false
    public private(set) var failure: String?
    @ObservationIgnored private var task: Task<Void,Never>?

    init(_ frame:ResearchDialogue, samples:[Episodes.ReadingSample], model:ModelChoice, limit:Int, grouped:Bool,
         joint:Bool = false, parent:UUID? = nil, policy:ResearchPipeline.ReviewPolicy? = nil, id:UUID = UUID()) {
        self.id = id
        self.frame = frame
        self.samples = samples
        self.model = model
        self.limit = limit
        self.grouped = grouped
        self.joint = joint
        self.parent = parent
        self.policy = policy
    }

    public func pause() { task?.cancel() }
    public func wait() async { await task?.value }

    public func readable(in episodes:Episodes) async -> Bool {
        for sample in samples {
            guard await episodes.readableSample(sample) else { return false }
        }
        return !Task.isCancelled && episodes.study === self
    }

    fileprivate func start(in episodes:Episodes, limit:Int) throws {
        guard !running, archiveID == nil, model == episodes.assistant.choice, episodes.studyModelAvailable,
              frame.step == .writing, !samples.isEmpty, (1...256).contains(limit) else {
            throw ResearchFailure("请核对任务、资料、模型和调用上限。")
        }
        self.limit = limit
        progress = ""
        failure = nil
        running = true
        task = Task { @MainActor in
            defer { running = false; task = nil }
            do {
                try Task.checkCancellation()
                let report = try await episodes.researchReport(frame, samples:samples, model:model, limit:limit,
                    grouped:grouped, joint:joint, parent:parent, policy:policy, started:{ self.stream = $0 }, progress:{ self.progress = $0 })
                archiveID = report.id
            } catch {
                failure = Task.isCancelled ? nil : error.localizedDescription
                // The context may have been revoked in flight. Do not leave a
                // preview behind after any failed source validation.
                if !Task.isCancelled, !(await readable(in:episodes)) { stream = nil }
            }
            progress = ""
        }
    }
}

extension Episodes {
    @discardableResult public func startStudy(_ frame:ResearchDialogue, samples:[ReadingSample], model:ModelChoice,
                                              limit:Int, grouped:Bool = false, joint:Bool = false, parent:UUID? = nil,
                                              policy:ResearchPipeline.ReviewPolicy? = nil) throws -> StudyRun {
        guard study?.running != true else { throw ResearchFailure("已有研究正在进行。") }
        let run = StudyRun(frame,samples:samples,model:model,limit:limit,grouped:grouped,joint:joint,parent:parent,policy:policy)
        try run.start(in:self,limit:limit)
        study = run
        return run
    }

    public func resumeStudy(_ run:StudyRun, limit:Int) throws {
        guard study === run else { throw ResearchFailure("任务已切换。") }
        try run.start(in:self,limit:limit)
    }
}
