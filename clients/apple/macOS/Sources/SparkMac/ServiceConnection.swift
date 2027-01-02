import Foundation

/// v1 credentials never enter defaults, URL parameters, diagnostics or redirect requests.
struct ServiceConnection: Sendable {
    struct EpisodeTerms: Decodable, Sendable {
        let paidModel: Bool
        let modelCost, audioUploadBytes: Int
        let result: String
        var payer: String? = nil
        var provider: String? = nil
        var model: String? = nil

        /// The model that the member chose and pays for directly. Nil while the service works without one.
        var ownModel: String? { paidModel && payer == "member" && model?.isEmpty == false ? model : nil }
        static func note(_ model: String) -> String { "翻译和小结用你选的 \(model)，费用由模型服务商向你收取。" }
        static let changed = "整理节目的模型或费用条件已变化"
        /// Whether these are still the terms that a preview named. The service itself compares only the name of the model.
        func still(_ model: String?, from provider: String?) -> Bool {
            ownModel == model && (model == nil || self.provider == provider)
        }
        /// The service charges nothing itself. Any other price is unknown here and stops the task.
        var acceptable: Bool {
            (!paidModel || ownModel != nil) && modelCost == 0 && audioUploadBytes == 0 && result == "private"
        }
    }
    struct Info: Decodable, Sendable {
        let version: Int
        let workspace, service, member, role: String
        let paired, episode: Bool
        var subscriptionSources: Bool? = nil
        var episodeTerms: EpisodeTerms? = nil
        var canRunEpisodes: Bool { episode && episodeTerms?.acceptable == true && ["owner", "member"].contains(role) }
        var accountSelfService: Bool? = nil
        var publicationHistory: Bool? = nil
        var canPublish: Bool { service == "cloud" && !paired && ["owner","member"].contains(role) && publicationHistory == true }
        var publicSources: Bool? = nil
        var publicManage: Bool? = nil
        /// Services released before the public directory omit these fields, so missing means off.
        var canUsePublicSources: Bool { canShare && publicSources == true }
        var publicationPictures: Bool? = nil
        var publicMarks: Bool? = nil
        /// Pictures keep their place in public text, and as many as an article can carry may be published.
        var publicationLayout: Bool? = nil
        var attachmentBytes: Int? = nil
        var attachmentLimit: Int { min(max(attachmentBytes ?? ServiceAttachments.formerBytes, 0), ServiceAttachments.maximumBytes) }
        private var canShare: Bool { canPublish && (deletionState == nil || deletionState == "active") }
        var canPublishPictures: Bool { canUsePublicSources && publicationPictures == true }
        var canPlacePictures: Bool { canPublishPictures && publicationLayout == true }
        var canUsePublicMarks: Bool { canShare && publicMarks == true }
        var canManagePublicSources: Bool { canUsePublicSources && publicManage == true && role == "owner" }
        var deletionState: String? = nil
        var deletionDueAt: Int? = nil
        var canManageAccount: Bool {
            service == "cloud" && !paired && role == "member" && accountSelfService == true
        }
        var continuity: ReviewCapabilities? = nil
        struct Shelf: Decodable, Sendable { var labels: Bool? = nil }
        var library: Shelf? = nil
        /// Older services reject a category and source, so a missing field means they are left out.
        var canLabel: Bool { library?.labels == true && ["owner", "member"].contains(role) }
        var investment: InvestmentCapability? = nil
        /// Services without research projects omit the field, so nothing about them is shown.
        var canResearch: Bool {
            investment?.version == 1 && investment?.projects == true && !paired && ["owner", "member"].contains(role)
        }
        /// Whether the service processes episodes with the model that a member chose. Only such a service hands out captions to fetch.
        var memberModels: Bool? = nil
        var canUseRelays: Bool { service == "cloud" && !paired && memberModels == true && ["owner", "member"].contains(role) }
        var taskExecution: Bool? = nil
        var canReadJobs: Bool {
            version == 1 && ["team", "cloud"].contains(service) && ["owner", "member"].contains(role)
        }
        var canUseTaskExecution: Bool {
            canReadJobs && taskExecution == true && (deletionState == nil || deletionState == "active")
        }
        var canSubmitJob: Bool { canUseTaskExecution && canRunEpisodes }
        var jobPause: Bool? = nil
        var jobBatch: Bool? = nil
        var subscriptionAutomation: Bool? = nil
        var subscriptionMeetings: Bool? = nil
        let remaining: Int
    }
    struct Document: Decodable, Identifiable, Sendable {
        let id, owner, title: String
        let rev: Int
        let body: String?
        let archived: Bool
        let attachments: [ServiceAttachments.Wire]?
        /// Only of a summary that the service wrote about a programme, a meeting or a theme of theirs.
        let digest: Digest?

        struct Digest: Decodable, Sendable, Equatable {
            let kind, category, source: String
            /// 「资料分类」 as the library names it.
            var materialClass: String? {
                ["show": "节目综述", "meeting": "大会综述", "topic": "专题综述"][kind].flatMap { ["播客", "会议"].contains(category) ? $0 : nil }
            }
        }

        init(id: String, owner: String, title: String, rev: Int, body: String?, archived: Bool,
             attachments: [ServiceAttachments.Wire]? = nil, digest: Digest? = nil) {
            self.digest = digest
            self.id = id
            self.owner = owner
            self.title = title
            self.rev = rev
            self.body = body
            self.archived = archived
            self.attachments = attachments
        }
    }
    struct Job: Decodable, Identifiable, Sendable {
        let id, state, stage: String
        let video, summary, transcript, error, source: String?
        var title: String? = nil
        var revision: Int? = nil
        var execution: Execution? = nil
        /// A finished task whose manuscript still lacks its summary.
        var canSummarize: Bool? = nil

        struct Execution: Decodable, Sendable {
            let location, waitReason: String
            let actions: [String]
        }
        var failureDescription: String? {
            switch error {
            case "youtube_access": "YouTube 拒绝访问，可能需要登录验证。未改用音轨。"
            case "youtube_limited": "YouTube 暂时限流，请稍后重试。"
            case "captions_pending": "近期发布，字幕可能还在生成，请稍后重试。"
            case "captions_incomplete": "字幕或转写未覆盖完整节目，未作为完整稿保存。请重试采集。"
            case "no_captions": "未取得字幕，请检查来源和转写授权。"
            case "model_unavailable": "文稿已保留。请检查服务端小结模型后重试。"
            case "interrupted": "服务中断，可重试当前步骤。"
            case "unavailable": "连接超时或服务不可用，请检查网络后重试。"
            case "stage_failed": "当前步骤失败，请检查服务后重试。"
            default: error
            }
        }
        var rawTranscriptBase64, rawTranscriptFormat, rawTranscriptSHA256: String?

        enum Action: String, CaseIterable {
            case status, cancel, retry, pause, resume

            var title: String {
                switch self {
                case .status: "查看"
                case .cancel: "取消"
                case .retry: "重试…"
                case .pause: "暂停"
                case .resume: "恢复"
                }
            }
        }

        func allows(_ action: Action, info: Info, batch: Bool = false) -> Bool {
            guard info.canReadJobs else { return false }
            let receipt = executionReceipt(for: info)
            if action == .retry, !batch, canSummarize == true, state == "done", receipt != nil {
                return info.canSubmitJob && info.remaining > 0
            }
            if action == .status { return receipt?.actions.contains("status") ?? true }
            guard receipt?.actions.contains(action.rawValue) == true,
                  !batch || info.canManageJobBatch else { return false }
            switch action {
            case .status: return true
            case .cancel: return ["queued", "running", "paused", "pausing"].contains(state)
            case .retry: return info.canSubmitJob && info.remaining > 0 && ["failed", "cancelled"].contains(state)
            case .pause: return info.jobPause == true && (state == "queued" || (state == "running" && stage == "collect"))
            case .resume: return info.canSubmitJob && info.jobPause == true && state == "paused"
            }
        }

        func executionReceipt(for info: Info) -> Execution? {
            guard info.canUseTaskExecution, execution?.location == info.service else { return nil }
            return execution
        }

        func canOpenResult(info: Info) -> Bool {
            state == "done" && executionReceipt(for: info)?.actions.contains("reader") == true
        }

        var progressLabel: String {
            let stageLabel = ["collect": "获取字幕", "summarize": "生成摘要"][stage] ?? "未知阶段"
            let stateLabel = [
                "queued": "等待中", "running": "处理中", "pausing": "本阶段结束后暂停",
                "paused": "已暂停", "cancelling": "正在取消", "cancelled": "已取消",
                "failed": "失败", "done": "已完成",
            ][state] ?? "未知状态"
            return stageLabel + " · " + stateLabel
        }

        func originalTranscript() throws -> EpisodeTranscript? {
            if rawTranscriptBase64 == nil && rawTranscriptFormat == nil && rawTranscriptSHA256 == nil {
                return nil // Older v1 workers only supplied the formatted manuscript.
            }
            guard let encoded = rawTranscriptBase64, let format = rawTranscriptFormat,
                  let digest = rawTranscriptSHA256,
                  encoded.utf8.count <= ((LocalLibrary.perFile + 2) / 3) * 4,
                  (source == "local_asr" ? format == "txt" : ["vtt","srt","txt"].contains(format)),
                  let data = Data(base64Encoded:encoded), data.base64EncodedString() == encoded else {
                throw LibraryIssue.changed
            }
            let original = try EpisodeTranscript(.init(data:data,ext:format,episodeTranscript:true))
            guard original.digest == digest else { throw LibraryIssue.changed }
            return original
        }
    }
    struct ListPage<T: Decodable & Sendable>: Decodable, Sendable {
        let items: [T]
        let next: String?
    }
    struct Revision: Decodable, Sendable { let id: String; let rev: Int }
    struct Preview: Decodable, Sendable, Equatable {
        let service, video, result, policy: String
        let paidModel, allowAudio: Bool
        let remaining: Int
        let modelCost, audioUploadBytes: Int
        var payer: String? = nil
        var provider: String? = nil
        var model: String? = nil

        var ownModel: String? { paidModel && payer == "member" && model?.isEmpty == false ? model : nil }

        func permits(service expected: String, video id: String?, audio: Bool) -> Bool {
            service == expected && !expected.isEmpty && video == id && allowAudio == audio &&
            policy == (audio ? "captions_then_confirmed_absence" : "captions_only") &&
            result == "private" && (!paidModel || ownModel != nil) && modelCost == 0 && audioUploadBytes == 0 &&
            remaining > 0
        }
    }
    struct Credential: Decodable, Sendable { let token: String }
    struct Failure: LocalizedError {
        let code: Int
        /// The service's machine-readable reason. Compare it with known values only, and never display it.
        var reason: String? = nil
        var field = ""
        var records: [String] = []
        /// The service refused because the model or its price is not the one that the member confirmed.
        var modelChanged: Bool { code == 409 && (reason == "terms_changed" || reason == "episode_terms_changed") }
        var errorDescription: String? {
            switch code {
            case 401,403: "凭据已失效或权限不足，请重新连接。"
            case 404: "内容已移除或不再共享。"
            case 409 where reason == "source_unreadable": SourceReach.refusal
            case 409 where modelChanged: EpisodeTerms.changed + "，这次没有提交。请重新预览后再确认。"
            case 409: "版本已变化，请保留草稿并重新读取。"
            case 413 where reason == "storage_limit": "你的存储空间已满，这次没有保存。请联系管理员提高上限。"
            case 413: "资料超过服务允许的大小。"
            case 429: "已达到本账号的任务限额。"
            case 503: "此服务尚未启用处理器。"
            case 507: "服务器的存储空间不足，这次没有保存。请联系管理员。"
            default: "无法完成请求，请检查地址、协议版本和服务状态。"
            }
        }
    }

    private struct Refusal: Decodable {
        let error: String?
        let field: String?
        let records: [String]?
    }

    let endpoint: URL
    private let token: String
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)
    let transport: Transport

    init(address: String, token: String, transport: @escaping Transport = ServiceConnection.transmit) throws {
        guard let parts = URLComponents(string:address), let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              ["","/"].contains(parts.path),
              parts.scheme == "https" || (parts.scheme == "http" && host == "127.0.0.1"),
              let url = parts.url, token.wholeMatch(of: /[a-zA-Z0-9_-]{32,128}/) != nil
        else { throw Failure(code:400) }
        self.endpoint = url
        self.token = token
        self.transport = transport
    }

    /// Seconds until a request is given up. Pictures and files can take a while on a slow line.
    static func patience(for request: URLRequest) -> TimeInterval {
        // The answer to `read` carries every attachment as base64.
        let answer = request.url?.lastPathComponent == "read" ? Double(ServiceAttachments.maximumBytes) * 4 / 3 : 0
        return 30 + max(Double(request.httpBody?.count ?? 0), answer) / 100_000
    }

    static func transmit(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = patience(for: request)
        let session = URLSession(configuration:config,delegate:NoRedirect(),delegateQueue:nil)
        defer { session.invalidateAndCancel() }
        return try await session.data(for:request)
    }

    func call<T: Decodable & Sendable>(_ op: String, _ payload: [String:Any] = [:]) async throws -> T {
        var request = URLRequest(url:endpoint.appending(path:"v1").appending(path:op))
        request.httpMethod = "POST"
        request.setValue("application/json",forHTTPHeaderField:"Content-Type")
        request.setValue("Bearer " + token,forHTTPHeaderField:"Authorization")
        request.setValue("Spark/1.0",forHTTPHeaderField:"User-Agent")
        let body = try JSONSerialization.data(withJSONObject:payload,options:.withoutEscapingSlashes)
        guard body.count <= 16 * 1024 * 1024 else { throw Failure(code:413) }
        request.httpBody = body
        let (bytes,response) = try await transport(request)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            let refusal = bytes.count <= 4096 ? try? JSONDecoder().decode(Refusal.self,from:bytes) : nil
            throw Failure(code:(response as? HTTPURLResponse)?.statusCode ?? 0,reason:refusal?.error,
                          field:refusal?.field ?? "",records:refusal?.records ?? [])
        }
        guard bytes.count < 64 * 1024 * 1024 else { throw Failure(code:413) }
        return try JSONDecoder().decode(T.self,from:bytes)
    }

    func requestClosure(reentered: String) async throws -> CloudAccountState {
        guard !reentered.isEmpty, reentered == token else { throw Failure(code: 403) }
        return try await call("account_delete_request", ["primaryToken": reentered, "confirm": true])
    }

    func capabilities() async throws -> Info {
        var info:Info = try await call("capabilities")
        guard info.version == 1, ["team","cloud"].contains(info.service) else {throw Failure(code:400)}
        if info.continuity?.version != 1 { info.continuity = nil }
        return info
    }

    func job(_ id: String) async throws -> Job {
        try await requestJob(id, action: .status)
    }

    func applyJobAction(_ action: Job.Action, to job: Job, info: Info, confirmed: Bool) async throws -> Job {
        guard action != .status, job.allows(action, info: info),
              !action.requiresConfirmation || confirmed else { throw Failure(code: 403) }
        // The service refuses when the member has chosen another model in the meantime.
        return try await requestJob(job.id, action: action, model: action == .retry ? info.episodeTerms?.ownModel : nil)
    }

    private func requestJob(_ id: String, action: Job.Action, model: String? = nil) async throws -> Job {
        try Task.checkCancellation()
        let job: Job = try await call(action.rawValue, model.map { ["id": id, "model": $0] } ?? ["id": id])
        guard job.id.utf8.elementsEqual(id.utf8) else { throw Failure(code: 404) }
        return job
    }

    func search(_ query:String) async throws -> [Document] {
        var after = ""
        var items = [Document]()
        var cursors: Set<String> = [""]
        repeat {
            let page: ListPage<Document> = try await call("search",["query":query,"after":after])
            items += page.items.filter{!$0.archived}
            guard let next = page.next else {return items}
            guard cursors.insert(next).inserted, items.count < 100000, !page.items.isEmpty else {throw Failure(code:400)}
            after = next
        } while true
    }

    func visibleVersions(_ ids:[String]) async throws -> [String:Int] {
        var versions = [String:Int]()
        for offset in stride(from:0,to:ids.count,by:500) {
            let batch = Array(ids.dropFirst(offset).prefix(500))
            let result:[String:Int] = try await call("versions",["ids":batch])
            versions.merge(result,uniquingKeysWith:{ _,new in new })
        }
        return versions
    }

    func read(_ id:String) async throws -> Document {
        let item:Document = try await call("read",["id":id])
        guard item.id == id, !item.archived else { throw Failure(code:404) }
        return item
    }

    func save(id:String, base:Int, title:String, body:String, request:String,
              attachments: ServiceAttachments = .empty, label: ShelfLabel? = nil) async throws -> Revision {
        var payload: [String:Any] = ["id":id,"base":base,"title":title,"body":body,"request":request]
        if let label {
            payload["category"] = label.category
            payload["source"] = label.source
        }
        if !attachments.items.isEmpty {
            guard attachments.isLocalSelection else { throw Failure(code:400) }
            payload["attachments"] = attachments.payload
        }
        return try await call("put",payload)
    }

    /// Text, revision and shares stay as they are.
    func label(_ id: String, _ label: ShelfLabel) async throws {
        let saved: ShelfLabel = try await call("label",["id":id,"category":label.category,"source":label.source])
        guard saved == label else { throw Failure(code:409) }
    }
}

/// Where an article stands on the shelf of a service. Only its owner sees the source.
struct ShelfLabel: Codable, Equatable, Sendable {
    let category: String
    let source: String

    init(_ article: Article) {
        category = Article.categories.dropFirst().contains(article.kind) ? article.kind : ""
        // Without a named source the library shows the folder, which says nothing outside this Mac.
        let folder = article.id.hasPrefix("local:")
            ? (String(article.id.dropFirst("local:".count)) as NSString).deletingLastPathComponent : nil
        let named = article.source != "本机" && article.source != folder
        var text = ""
        for scalar in (named ? article.source : "").unicodeScalars {
            text.unicodeScalars.append(scalar.properties.generalCategory == .control
                                       || ["\u{2028}","\u{2029}"].contains(scalar) ? " " : scalar)
        }
        text = String(String.UnicodeScalarView(text.trimmingCharacters(in:.whitespacesAndNewlines).unicodeScalars.prefix(200)))
        source = text.trimmingCharacters(in:.whitespacesAndNewlines)
    }
}

struct ServiceLink: Identifiable, Sendable {
    let api: ServiceConnection
    let info: ServiceConnection.Info
    let connectionSession = UUID()
    var id: String { info.workspace }
    var name: String { info.service == "team" ? "Spark Team" : "Spark Cloud" }
    var label: String { name + " · " + (api.endpoint.host ?? "") + " · " + String(info.member.prefix(8)) }
}
