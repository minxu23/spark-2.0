import Foundation

/// What a phone may change on the service. Documents and tasks follow a tap of the person on that very thing.
/// Reading state follows what the person did, while syncing is on.
public actor WritingClient {
    enum Operation: String {
        case put, archive, restore, visit, preview, submit, pause, resume, cancel, retry
        case personal = "personal_patch"
        case reading = "reading_save"
        case handoff = "handoff_issue"
        case project = "investment_create"
        case research = "investment_write"
        case begin = "research_start"
        case end = "research_stop"
    }

    public struct Attachment: Sendable {
        public let name: String
        public let data: Data

        public init(name: String, data: Data) { (self.name, self.data) = (name, data) }
    }

    /// The conditions the service names before an episode is processed.
    public struct EpisodeOffer: Decodable, Sendable, Equatable {
        public let video, result: String
        public let allowAudio, paidModel: Bool
        public let modelCost, audioUploadBytes, remaining: Int

        public let payer, model: String?

        /// The model that the person chose and pays for directly.
        public var ownModel: String? { paidModel && payer == "member" && model?.isEmpty == false ? model : nil }
        /// A price of the service itself, an upload of audio or a result that others see is not offered on a phone.
        public var isAcceptable: Bool { (!paidModel || ownModel != nil) && modelCost == 0 && audioUploadBytes == 0 && result == "private" }
    }

    private struct Written: Decodable { let id: String; let rev: Int }
    private struct Task: Decodable { let id: String }

    private let route: ServiceRoute
    private let token: String
    private let send: SparkTransport.Send
    private var preferred = 0

    public init(route: ServiceRoute, token: String, send: @escaping SparkTransport.Send = SparkTransport.send) {
        (self.route, self.token, self.send) = (route, token, send)
    }

    /// Moves on to the next address only when nothing was sent. After `lost` nobody knows whether the service acted.
    private func call<T: Decodable>(_ operation: Operation, _ payload: [String: Any]) async throws -> T {
        // Starts with the address that answered last.
        var problem = ReadingProblem.unreachable
        for index in route.addresses.indices.map({ (preferred + $0) % route.addresses.count }) {
            let address = route.addresses[index]
            do {
                let request = try ReadingClient.request(operation.rawValue, at: address, bearer: token, payload: payload)
                let (data, response) = try await send(request, route.certificate, .init(idle: 15, total: operation == .put ? 180 : 30))
                preferred = index
                return try ReadingClient.decode(data, response)
            } catch ReadingProblem.unreachable {
                continue
            } catch ReadingProblem.certificate {
                // Another computer has this address now. Nothing was sent to it.
                problem = .certificate
            } catch is CancellationError {
                throw ReadingProblem.lost
            }
        }
        throw problem
    }

    /// Research on the service. The same task is started once, however often it is sent.
    public func startResearch(_ task: ResearchTask, model: CloudResearchCapability.Model?) async throws -> ResearchProgress { try await call(.begin, task.payload(model)) }
    public func stopResearch(_ id: UUID) async throws -> ResearchProgress { try await call(.end, ["id": id.uuidString]) }

    /// Stores a new private document. The same request with the same content is stored once, however often it is sent.
    public func create(id: String, request: String, title: String, body: String, label: (category: String, source: String)?,
                       attachments: [Attachment], of original: String? = nil) async throws {
        var payload: [String: Any] = ["id": id, "base": 0, "request": request, "title": title, "body": body]
        // Only the library of a phone asks where a copy came from.
        if let original { payload["of"] = original }
        if let label { (payload["category"], payload["source"]) = (label.category, label.source) }
        if !attachments.isEmpty { payload["attachments"] = Self.fields(attachments) }
        let written: Written = try await call(.put, payload)
        guard written.id == id, written.rev == 1 else { throw ReadingProblem.unreadable }
    }

    private static func fields(_ attachments: [Attachment]) -> [[String: String]] {
        attachments.map { ["name": $0.name, "data": $0.data.base64EncodedString(), "sha256": SparkTransport.fingerprint($0.data)] }
    }

    /// Replaces the text of the person's own article and returns the new revision. The service stops sharing it.
    /// Attachments stay unless new ones are given, which take the place of all of them. Labels stay, because they are not named here.
    public func save(id: String, base: Int, request: String, title: String, body: String, attachments: [Attachment]? = nil) async throws -> Int {
        var payload: [String: Any] = ["id": id, "base": base, "request": request, "title": title, "body": body]
        if let attachments { payload["attachments"] = Self.fields(attachments) }
        let written: Written = try await call(.put, payload)
        guard written.id == id, written.rev > base else { throw ReadingProblem.unreadable }
        return written.rev
    }

    /// When this device was here before, and nil the first time. The service remembers that it is here now.
    public func visit() async throws -> Int? {
        struct Visit: Decodable { let since: Int? }
        let visit: Visit = try await call(.visit, [:])
        return visit.since
    }

    /// Moves the person's own article into the trash or back. Either one ends the sharing.
    public func setArchived(_ archived: Bool, id: String, rev: Int) async throws {
        let written: Written = try await call(archived ? .archive : .restore, ["id": id, "rev": rev])
        guard written.id == id else { throw ReadingProblem.unreadable }
    }

    /// One change of the personal state. It carries its own request, so the same patch can be sent again after a lost reply.
    public struct Patch: Sendable {
        public struct Mark: Sendable, Equatable {
            public let section: ReadingSection
            public let paragraph: Int
            public let range: Range<Int>
            public let quote, note: String

            public init(section: ReadingSection, paragraph: Int, range: Range<Int>, quote: String, note: String) {
                (self.section, self.paragraph, self.range, self.quote, self.note) = (section, paragraph, range, quote, note)
            }
        }

        public var read, starred, later: Bool?
        /// Empty takes the remark away.
        public var remark: String?
        /// All tags of the article. Empty takes them away.
        public var tags: [String]?
        public var positions = [String: PersonalPosition]()
        public var marks = [String: Mark]()
        /// New words for marks whose place stays as it is.
        public var notes = [String: String]()
        public var removed = [String]()
        let request = UUID().uuidString

        public init() {}

        public var isEmpty: Bool {
            read == nil && starred == nil && later == nil && remark == nil && tags == nil && positions.isEmpty && marks.isEmpty && notes.isEmpty && removed.isEmpty
        }

        func payload(kind: ResourceKind, id: String, rev: Int, version: Int) -> [String: Any] {
            var fields = [String: Any](), remove = removed.sorted().map { "marksByID." + $0 }
            for (name, value) in [("read", read), ("starred", starred), ("later", later)] { if let value { fields[name] = value } }
            if let remark { if remark.isEmpty { remove.append("remark") } else { fields["remark"] = remark } }
            if let tags { if tags.isEmpty { remove.append("tags") } else { fields["tags"] = tags } }
            if !positions.isEmpty {
                fields["positions"] = positions.mapValues { place in
                    var value = [String: Any]()
                    if let section = place.section { value["section"] = section.rawValue }
                    if let paragraph = place.paragraph { value["paragraph"] = paragraph }
                    if let page = place.page { value["page"] = page }
                    return value
                }
            }
            var all: [String: Any] = notes.mapValues { ["note": $0] }
            for (name, mark) in marks {
                all[name] = ["section": mark.section.rawValue, "paragraph": mark.paragraph, "start": mark.range.lowerBound,
                             "end": mark.range.upperBound, "quote": mark.quote, "note": mark.note] as [String: Any]
            }
            if !all.isEmpty { fields["marksByID"] = all }
            var payload: [String: Any] = ["target": ["kind": kind.rawValue, "id": id], "sourceRev": rev, "baseVersion": version, "request": request]
            if !fields.isEmpty { payload["set"] = fields }
            if !remove.isEmpty { payload["remove"] = remove }
            return payload
        }
    }

    /// Returns the new version of the personal state.
    public func patch(_ patch: Patch, kind: ResourceKind, id: String, rev: Int, version: Int) async throws -> Int {
        let payload = patch.payload(kind: kind, id: id, rev: rev, version: version)
        let receipt: PersonalPatchReceipt
        do {
            receipt = try await call(.personal, payload)
        } catch ReadingProblem.lost {
            // The service answers the same request with the same receipt.
            receipt = try await call(.personal, payload)
        }
        return receipt.version
    }

    /// Saves the place together with every paragraph note, because the service replaces the whole list.
    public func reading(_ document: ReaderDocument, section: ReadingSection, paragraph: Int, marks: [ReadingMark],
                        settled: [String] = []) async throws -> ReaderDocument {
        var payload: [String: Any] = [
            "kind": document.kind.rawValue, "id": document.id, "rev": document.rev, "version": document.version,
            "section": section.rawValue, "paragraph": paragraph,
            "marks": marks.map { ["section": $0.section.rawValue, "paragraph": $0.paragraph, "note": $0.note] as [String: Any] }
        ]
        // An older service would ignore it and lose the note.
        if !settled.isEmpty { payload["settled"] = settled }
        let receipt: ReadingSaveReceipt = try await call(.reading, payload)
        return document.saved(version: receipt.version, section: section, paragraph: paragraph, marks: marks)
    }

    /// A reference that lets another device of this person open the same thing within a few minutes.
    public func handOver(_ type: ContinuityType, _ target: ContinuityTarget, version: Int, rev: Int?) async throws -> SparkHandoffPayload {
        var payload: [String: Any] = ["type": type.rawValue, "target": ["kind": target.kind, "id": target.id ?? ""], "stateVersion": version]
        if let rev { payload["sourceRev"] = rev }
        let receipt: HandoffReceipt = try await call(.handoff, payload)
        guard let handoff = SparkHandoffPayload(workspace: receipt.workspace, ref: receipt.ref) else { throw ReadingProblem.unreadable }
        return handoff
    }

    private struct Made: Decodable { let id: String }

    /// Starts a research project and returns its name on the service. The same request makes it once.
    public func createResearch(request: String, kind: String, name: String, zone: String) async throws -> String {
        let made: Made = try await call(.project, ["request": request, "kind": kind, "data": ["name": name, "timezone": zone]])
        return made.id
    }

    /// Stores all of the changes or none of them. The same request is stored once, however often it is sent.
    public func writeResearch(_ project: String, request: String, changes: [ResearchChange], material: InvestmentValue? = nil) async throws {
        var payload: [String: Any] = ["id": project, "request": request,
                                      "changes": changes.map { ["type": $0.type, "id": $0.id, "base": $0.base, "data": $0.data.json] as [String: Any] }]
        if let material { payload["material"] = material.json }
        let made: Made = try await call(.research, payload)
        guard made.id == project else { throw ReadingProblem.unreadable }
    }

    /// Starts nothing. It only asks what would happen.
    public func offer(video: String, allowAudio: Bool) async throws -> EpisodeOffer {
        let offer: EpisodeOffer = try await call(.preview, ["video": video, "allowAudio": allowAudio])
        guard offer.video == video, offer.allowAudio == allowAudio else { throw ReadingProblem.unreadable }
        return offer
    }

    /// Returns the id of the task. The same request starts it once.
    public func submit(request: String, video: String, allowAudio: Bool, model: String? = nil) async throws -> String {
        var payload: [String: Any] = ["request": request, "video": video, "allowAudio": allowAudio]
        if let model { payload["model"] = model }
        let task: Task = try await call(.submit, payload)
        return task.id
    }

    public enum TaskAction: String, Sendable, CaseIterable { case pause, resume, cancel, retry }

    public func act(_ action: TaskAction, on id: String, model: String? = nil) async throws {
        let operation: Operation = switch action { case .pause: .pause; case .resume: .resume; case .cancel: .cancel; case .retry: .retry }
        let task: Task = try await call(operation, model.map { ["id": id, "model": $0] } ?? ["id": id])
        guard task.id == id else { throw ReadingProblem.unreadable }
    }
}
