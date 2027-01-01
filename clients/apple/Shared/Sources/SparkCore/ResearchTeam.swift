import Foundation
import CryptoKit

extension ResearchPipeline {
    public enum Role: String, CaseIterable, Codable, Sendable {
        case research = "研究", author = "写作", critic = "审阅", editor = "主编"
    }
    public struct Team: Sendable {
        public let models: [Role:String]
        public let reserve: String?
        public init(research:String, author:String, critic:String, editor:String, reserve:String? = nil) {
            models = [.research:research,.author:author,.critic:critic,.editor:editor]
            self.reserve = reserve
        }
    }
    public struct Unavailable: LocalizedError {
        public let status: Int
        public init(_ status:Int) { self.status = status }
        public var errorDescription: String? { "模型服务 HTTP \(status)，请检查服务可用性及额度。" }
        var retryable: Bool { [402,429,502,503,504].contains(status) }
    }

    struct Snapshot: Codable {
        let scope: String
        var attempts: Int
        var answers: [String:String]
        var trace: [String]
        var switched: Role?
        var task: UUID?
        var draft: ResearchVersions.Version?
        var deliveries: [ResearchTrace.Delivery]?
    }
    static func digestKey(_ strings:[String]) throws -> String {
        SHA256.hash(data:try JSONEncoder().encode(strings)).map { String(format:"%02x",$0) }.joined()
    }

    // Store approved responses only. Never store prompts, credentials, or service errors.
    func saveProgress() throws {
        guard !readingCheckpoint, let file = checkpoint else { return }
        let fm = FileManager.default
        try fm.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true,
                               attributes:[.posixPermissions:0o700])
        guard (try? file.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink) != true else {
            throw ResearchFailure("断点路径无效。")
        }
        let temp = file.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at:temp) }
        let data = try JSONEncoder().encode(snapshot)
        guard fm.createFile(atPath:temp.path,contents:data,attributes:[.posixPermissions:0o600]) else {
            throw ResearchFailure("无法保存研究断点。")
        }
        if fm.fileExists(atPath:file.path) { _ = try fm.replaceItemAt(file,withItemAt:temp) }
        else { try fm.moveItem(at:temp,to:file) }
    }

    public typealias SendRequest = @MainActor (String,Request) async throws -> String

    /// Rebuild readable stages from accepted replies without a transport, a
    /// charge or a write. Requires the same authorized inputs as a normal run.
    public func readCheckpoint(_ team:Team, directory:URL, identity:String = "",
                               updating previous:ResearchArchive? = nil, sourceIDs:[String] = []) async throws -> ResearchStream? {
        guard tracking, !running, snapshot.scope.isEmpty else { throw ResearchFailure("请用新的研究会话读取断点。") }
        readingCheckpoint = true
        defer { readingCheckpoint = false }
        do {
            _ = try await runTeam(team,directory:directory,identity:identity,updating:previous,sourceIDs:sourceIDs,
                                  send:{ _,_ in throw EndOfPreview() })
        } catch is EndOfPreview {}
        return snapshot.answers.isEmpty ? nil : stream
    }

    public func runTeam(_ team:Team, directory:URL? = nil, identity:String = "",
                        updating previous: ResearchArchive? = nil, sourceIDs: [String] = [], parallelReading: Bool = false, parallelBatches: Bool = false, batchWidth: Int = 2, send:@escaping SendRequest, progress:@escaping Progress = { _ in }) async throws -> Report {
        guard !running else { throw ResearchFailure("研究正在进行中。") }
        running = true
        // Reuse the explicitly configured editor, never introduce an unapproved provider.
        editorChecksSelfReview = tracking && team.models[.author] == team.models[.critic]
            && team.models[.editor] != team.models[.author]
        var succeeded = false
        defer {
            if tracking && !succeeded { stream.stop() }
            running = false
            editorChecksSelfReview = false
            overlapReaders = false
            overlapBatches = false
        }
        overlapReaders = parallelReading && tracking && team.reserve == nil && team.models[.research] != team.models[.critic]
        overlapBatches = parallelBatches && tracking && team.reserve == nil && !readingCheckpoint
        overlapWidth = min(4,max(1,batchWidth))
        prior = tracking ? previous : nil
        sourceIdentities = sourceIDs
        var fields = [tracking ? "spark-topic-35.1" : "spark-research-22",identity,question,String(chapterLimit),team.reserve ?? ""]
        if policy != .baseline { fields.append("review-v51-"+policy.rawValue) }
        if policy == .directed { fields.append("directed-v66") }
        if policy == .convergent { fields.append("convergent-v1") }
        if policy == .atomic { fields.append("atomic-v2") }
        isHomogeneousTeam = Set(team.models.values).count <= 1
        if let followUp {
            try validateScope(sourceIDs)
            fields += [followUp.snapshot] + sourceIDs + followUp.permits.sorted()
        }
        if let prior {
            fields += [prior.id.uuidString] + prior.reviews.map { $0.id.uuidString }
        }
        fields += Role.allCases.map { team.models[$0] ?? "" }
        for s in corpus.sources {
            fields += [s.title,String(s.paragraphs.count)] + s.paragraphs
            if !s.assessments.isEmpty {
                fields += ["triage",String(s.assessments.count)]
                for n in s.assessments.keys.sorted() { fields += [String(n),s.assessments[n] ?? ""] }
            }
        }
        let scope = try Self.digestKey(fields)
        guard snapshot.scope.isEmpty || snapshot.scope == scope else { throw ResearchFailure("研究范围已变化，请重新开始。") }
        checkpoint = directory?.appendingPathComponent(scope+".resume")
        if snapshot.scope.isEmpty {
            if let file = checkpoint, FileManager.default.fileExists(atPath:file.path) {
                guard try file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey]).isRegularFile == true,
                      try file.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink != true else { throw ResearchFailure("断点文件无效。") }
                let state = try JSONDecoder().decode(Snapshot.self,from:Data(contentsOf:file))
                guard state.scope == scope, state.attempts >= 0 else { throw ResearchFailure("断点与任务不匹配。") }
                snapshot = state
                calls = state.attempts
            } else { snapshot = .init(scope:scope,attempts:calls,answers:[:],trace:[]) }
        }
        if tracking {
            // Old checkpoints have no UUID. A scoped digest gives them a repeatable key.
            if snapshot.task == nil && snapshot.answers.isEmpty && !readingCheckpoint { snapshot.task = UUID() }
            stream.taskKey = snapshot.task?.uuidString ?? scope
            stream.topicKey = previous?.versions?.topicKey ?? previous?.id.uuidString ?? stream.taskKey
            stream.restored = snapshot.draft
        }
        if !snapshot.answers.isEmpty { progress("恢复上次研究，已保留 \(snapshot.answers.count) 项有效结果") }
        var result = try await runEdited(ask:{ [self] request in
            let role: Role = editorChecksSelfReview && request.stage == .crossCheck ? .editor : request.stage.role
            guard let primary = team.models[role] else { throw ResearchFailure("尚未配置研究角色。") }
            let target = snapshot.switched == role ? (team.reserve ?? primary) : primary
            let start = ContinuousClock.now
            do { return try await send(target,request) }
            catch let failure as Unavailable where failure.retryable {
                try Task.checkCancellation()
                guard let reserve = team.reserve, (snapshot.switched == nil || snapshot.switched == role),
                      target != reserve, !team.models.values.contains(reserve) else { throw failure }
                guard calls < limit else { throw ResearchFailure("调用预算不足，未切换模型。") }
                let line = "\(role.rawValue) · HTTP \(failure.status) · \(primary) → \(reserve)"
                if snapshot.switched == nil {
                    snapshot.switched = role
                    snapshot.trace.append(line)
                    progress(line)
                }
                var failed = ResearchTrace.Delivery(stage:request.stage.rawValue, target:"HTTP " + String(failure.status),
                                                     context:request.context, passages:tracePassages)
                failed.attemptMS = ResearchStream.elapsedMS(since:start)
                failed.answered = false
                failed.outcome = .interrupted
                trace.deliveries.append(failed)
                snapshot.deliveries = trace.deliveries
                try charge()
                return try await send(reserve,request)
            }
        },progress:progress)
        try Task.checkCancellation()
        if tracking {
            result.versions?.taskKey = stream.taskKey
            result.versions?.topicKey = stream.topicKey
            stream.finish(result)
            trace.milestones = stream.milestones
        }
        succeeded = true
        let history = "\n\n## 模型记录\n\n"+(Role.allCases.map { $0.rawValue+"　"+(team.models[$0] ?? "") }+(editorChecksSelfReview ? ["独立复核与终审　"+(team.models[.editor] ?? "")] : [])+snapshot.trace).joined(separator:"\n\n")
        if let notes = result.notebook {
            var report = result
            report.notebook = notes+history
            return report
        }
        return Report(markdown:result.markdown+history,citedSources:result.citedSources,unresolved:result.unresolved,claims:result.claims,versions:result.versions)
    }
    public func discardCheckpoint() throws {
        guard !running, let file = checkpoint, FileManager.default.fileExists(atPath:file.path) else { return }
        try FileManager.default.removeItem(at:file)
    }
}
extension ResearchPipeline.Stage {
    public var role: ResearchPipeline.Role {
        switch self {
        case .plan,.read: .research
        case .challenge,.review,.recheck,.consistency,.crossCheck: .critic
        case .adjudicate: .editor
        case .write,.revise,.summary,.insights: .author
        }
    }
}
