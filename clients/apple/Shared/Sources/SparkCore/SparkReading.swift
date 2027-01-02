import CryptoKit
import Foundation

public enum ReadingProblem: Error, Equatable, Sendable {
    /// No address answered, so the request never left this device.
    case unreachable
    /// The request was sent but no complete reply arrived. The service may have acted on it.
    case lost
    /// The certificate is not the one from the QR code, or the system does not trust it.
    case certificate
    case refused(status: Int, reason: String?)
    /// The thirty days of this device are over. Nobody took its access away.
    case expired
    /// The passages a discussion quotes were edited. The access to them is still there.
    case revised
    case unreadable
    /// The answering service is not the kind the QR code named.
    case wrongService

    /// What was read before must leave the screen, whether the device or only the item lost its access.
    public var hidesContent: Bool {
        switch self {
        case .refused(403, _), .refused(404, _), .expired, .revised: true
        default: false
        }
    }

    /// The computer of the service has no room left, for anybody.
    public var isFullDisk: Bool { if case .refused(507, _) = self { true } else { false } }

    /// The credential itself no longer works, as opposed to one document or one operation.
    public var endsSession: Bool {
        switch self {
        // Spark itself never answers 401 to a credential. Something in between does, and that says nothing about the access.
        case .refused(403, "access_denied"), .refused(403, "pairing_pending"), .wrongService, .expired,
             // The account waits for deletion. No device of it may read any more.
             .refused(403, "account_pending"), .refused(403, "account_frozen"): true
        default: false
        }
    }
}

/// One HTTPS exchange. The certificate rule belongs to the request, never to the whole app.
public enum SparkTransport {
    public struct Limits: Sendable, Equatable {
        /// Seconds without any data, including the time to connect.
        public let idle: TimeInterval
        public let total: TimeInterval

        public init(idle: TimeInterval, total: TimeInterval) {
            self.idle = idle
            self.total = total
        }
    }

    public typealias Send = @Sendable (URLRequest, _ certificate: String?, Limits) async throws -> (Data, HTTPURLResponse)

    static let maxResponseBytes: Int64 = 64 * 1024 * 1024

    public static func fingerprint(_ der: Data) -> String {
        SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
    }

    public static let send: Send = { request, certificate, limits in
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = limits.idle
        config.timeoutIntervalForResource = limits.total
        config.waitsForConnectivity = false
        let guardian = Guardian(certificate: certificate)
        let session = URLSession(configuration: config, delegate: guardian, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw ReadingProblem.unreadable }
            return (data, http)
        } catch let problem as ReadingProblem {
            throw problem
        } catch {
            try Task.checkCancellation()
            if guardian.refused { throw ReadingProblem.certificate }
            if guardian.tooLong { throw ReadingProblem.unreadable }
            switch (error as? URLError)?.code {
            case .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid,
                 .serverCertificateHasUnknownRoot: throw ReadingProblem.certificate
            default: throw guardian.sent ? ReadingProblem.lost : ReadingProblem.unreachable
            }
        }
    }

    private final class Guardian: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let certificate: String?
        private let lock = NSLock()
        private var state = (refused: false, sent: false, tooLong: false)
        private var watch: NSKeyValueObservation?

        init(certificate: String?) { self.certificate = certificate }

        var refused: Bool { lock.withLock { state.refused } }
        var sent: Bool { lock.withLock { state.sent } }
        var tooLong: Bool { lock.withLock { state.tooLong } }

        /// Ends an answer that is longer than any answer of Spark before it fills the memory.
        func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
            watch = task.observe(\.countOfBytesReceived) { [weak self] task, _ in
                guard task.countOfBytesReceived > SparkTransport.maxResponseBytes, let self else { return }
                lock.withLock { self.state.tooLong = true }
                task.cancel()
            }
        }

        func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust else {
                return completionHandler(.performDefaultHandling, nil)
            }
            guard let certificate else { return completionHandler(.performDefaultHandling, nil) }
            guard let trust = challenge.protectionSpace.serverTrust,
                  let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf = chain.first,
                  SparkTransport.fingerprint(SecCertificateCopyData(leaf) as Data) == certificate
            else {
                lock.withLock { state.refused = true }
                return completionHandler(.cancelAuthenticationChallenge, nil)
            }
            completionHandler(.useCredential, URLCredential(trust: trust))
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
            let sent = metrics.transactionMetrics.contains { $0.requestStartDate != nil }
            lock.withLock { state.sent = state.sent || sent }
        }
    }
}

/// Everything a phone may ask. No operation here writes documents, reading state or tasks,
/// and there is no way to name another one. `WritingClient` holds those that do.
public actor ReadingClient {
    enum Operation: String, CaseIterable {
        case capabilities, shelf, reader, read, brief, jobs, related
        case facets = "shelf_facets"
        case recent = "continuity_list"
        case review = "review_get"
        case personal = "personal_get"
        case earlier = "reading_earlier"
        case report = "report_get"
        case pull, versions
        case resolve = "handoff_resolve"
        case projects = "investment_list"
        case project = "investment_get"
        case agenda = "investment_today"
        case material = "investment_material_read"
        case prepare = "research_prepare"
        case tasks = "research_list"
        case findings = "research_findings"
        case status = "pair_status"
        case leave = "pair_leave"
    }

    public nonisolated let route: ServiceRoute
    private let token: String
    private let send: SparkTransport.Send
    private var preferred = 0
    /// Answers come from the library of this phone, which says more about its rows than a service may.
    private let isLibrary: Bool
    public typealias Files = @Sendable (_ id: String, _ revision: Int) async throws -> (files: [String: Data], damaged: Int)
    /// Straight from that library. A paper can be too large to pass through an answer.
    private let files: Files?

    public init(route: ServiceRoute, token: String, isLibrary: Bool = false, files: Files? = nil, send: @escaping SparkTransport.Send = SparkTransport.send) {
        self.route = route
        self.isLibrary = isLibrary
        self.files = files
        self.token = token
        self.send = send
    }

    static func limits(_ operation: String, tried: Bool) -> SparkTransport.Limits {
        // `read` carries every attachment as base64, about 14 MB. Mac and Web wait about as long.
        let total: TimeInterval = operation == "read" ? 180 : operation == "reader" ? 90 : 30
        return .init(idle: tried ? 30 : 8, total: total)
    }

    static func request(_ operation: String, at address: URL, bearer: String, payload: [String: Any]) throws -> URLRequest {
        var request = URLRequest(url: address.appending(path: "v1").appending(path: operation))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer " + bearer, forHTTPHeaderField: "Authorization")
        request.setValue("Spark/2.0", forHTTPHeaderField: "User-Agent")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload, options: .withoutEscapingSlashes)
        return request
    }

    private struct Refusal: Decodable {
        let error: String?
        let changed, expired: Bool?
    }

    static func decode<T: Decodable>(_ data: Data, _ response: HTTPURLResponse, limit: Int64 = SparkTransport.maxResponseBytes) throws -> T {
        guard response.statusCode == 200 else {
            let refusal = data.count <= 4096 ? try? JSONDecoder().decode(Refusal.self, from: data) : nil
            switch (response.statusCode, refusal?.error) {
            case (403, "access_denied") where refusal?.expired == true: throw ReadingProblem.expired
            case (404, "not_found") where refusal?.changed == true: throw ReadingProblem.revised
            default: throw ReadingProblem.refused(status: response.statusCode, reason: refusal?.error)
            }
        }
        guard data.count < limit, let value = try? JSONDecoder().decode(T.self, from: data) else {
            throw ReadingProblem.unreadable
        }
        return value
    }

    private func call<T: Decodable>(_ operation: Operation, _ payload: [String: Any] = [:]) async throws -> T {
        // Start with the address that answered last. All of these only read, so asking again is safe.
        let count = route.addresses.count
        var problem = ReadingProblem.unreachable
        for index in (0..<count).map({ (preferred + $0) % count }) {
            do {
                let request = try Self.request(operation.rawValue, at: route.addresses[index], bearer: token, payload: payload)
                let (data, response) = try await send(request, route.certificate,
                                                      Self.limits(operation.rawValue, tried: count == 1 || index == answered))
                try Task.checkCancellation()
                (preferred, answered) = (index, index)
                return try Self.decode(data, response, limit: isLibrary ? .max : SparkTransport.maxResponseBytes)
            } catch let failure as ReadingProblem {
                switch failure {
                case .unreachable: if index == answered { answered = nil }
                case .lost, .certificate: problem = failure
                default: throw failure
                }
            }
        }
        throw problem
    }

    private var answered: Int?

    // MARK: Pairing

    public struct Paired: Sendable {
        public let client: ReadingClient
        public let token: String
        public let status: PairingStatus
    }

    /// Exchanges the one-time code. Pass the same `credential` when the person tries again after `lost`.
    public static func pair(_ link: PairingLink, label: String, credential: String,
                            send: @escaping SparkTransport.Send = SparkTransport.send) async throws -> Paired {
        var problem = ReadingProblem.unreachable
        for address in link.route.addresses {
            let client = ReadingClient(route: link.route, token: credential, send: send)
            await client.start(at: address)
            do {
                let request = try Self.request("redeem", at: address, bearer: link.code,
                                               payload: ["label": label, "next": credential])
                let (data, response) = try await send(request, link.route.certificate, limits("redeem", tried: false))
                let receipt: Receipt = try decode(data, response)
                // A service that ignores the chosen credential names its own. Follow the service.
                let owner = receipt.token == credential ? client :
                    ReadingClient(route: link.route, token: receipt.token, send: send)
                await owner.start(at: address)
                do { return try await owner.confirmed(token: receipt.token, service: link.service) } catch ReadingProblem.unreachable {
                    // The code is used up already, so this is not the same as never having reached the service.
                    throw ReadingProblem.lost
                }
            } catch let failure as ReadingProblem {
                switch failure {
                case .unreachable: continue
                case .certificate: problem = failure
                case .lost, .refused(_, "pairing_used"), .refused(_, "invalid_credential"):
                    // This phone may already hold the code: ask with the credential it chose.
                    do {
                        return try await client.confirmed(token: credential, service: link.service)
                    } catch ReadingProblem.refused(_, "access_denied") {
                        throw failure
                    } catch ReadingProblem.unreachable {
                        throw failure
                    }
                default: throw failure
                }
            }
        }
        throw problem
    }

    private struct Receipt: Decodable { let token: String }

    private func start(at address: URL) {
        preferred = route.addresses.firstIndex(of: address) ?? 0
    }

    private func confirmed(token: String, service: ServiceMode) async throws -> Paired {
        let status = try await self.status()
        guard status.service == service.rawValue else {
            try? await leave()
            throw ReadingProblem.wrongService
        }
        return Paired(client: self, token: token, status: status)
    }

    public func status() async throws -> PairingStatus { try await call(.status) }

    private struct Left: Decodable { let revoked: Bool }

    /// Gives up this device's own credential, before or after it was allowed.
    public func leave() async throws { let _: Left = try await call(.leave) }

    // MARK: Reading

    public func capabilities() async throws -> Capabilities {
        let info: Capabilities = try await call(.capabilities)
        guard info.version == 1, info.parsedService != nil else { throw ReadingProblem.unreadable }
        return info
    }

    public func shelf(query: String = "", today: Int = 0, after: String = "",
                      filter: ShelfFilter = ShelfFilter(), order: ShelfOrder = .newest, also: Set<String> = []) async throws -> ShelfPage {
        var input = filter.payload.merging(["query": query, "today": today, "after": after]) { $1 }
        if order != .newest { input["order"] = order.rawValue }
        guard isLibrary else {
            let page: ShelfPage = try await call(.shelf, input)
            return page.fromService()
        }
        if [.shared, .cloud].contains(filter.list) { input["list"] = filter.list.rawValue }
        if !also.isEmpty { input["also"] = Array(also) }
        return try await call(.shelf, input)
    }

    public func facets() async throws -> ShelfFacets { try await call(.facets) }

    // MARK: Research that the service does by itself

    public func researchState() async throws -> CloudResearchState { try await call(.capabilities) }
    public func researchTasks() async throws -> [CloudResearchTask] {
        let list: CloudResearchList = try await call(.tasks)
        return list.items
    }
    /// What it can use and what it costs at most. Nothing starts.
    public func prepareResearch(_ materials: [String], question: String) async throws -> CloudResearchOffer {
        try await call(.prepare, ["materials": materials, "question": question])
    }
    public func researchFindings(_ id: UUID, after: Int) async throws -> CloudResearchFindings {
        try await call(.findings, ["id": id.uuidString, "after": after])
    }

    public func brief(today: Int) async throws -> DailyBrief { try await call(.brief, ["today": today]) }

    /// Articles about the same thing, each with the words that say so.
    public func related(kind: ResourceKind, id: String) async throws -> [(item: ShelfItem, words: [String])] {
        struct Row: Decodable, Sendable {
            let item: ShelfItem, words: [String]
            private enum CodingKeys: String, CodingKey { case words }
            init(from decoder: Decoder) throws {
                item = try ShelfItem(from: decoder)
                words = try decoder.container(keyedBy: CodingKeys.self).decodeIfPresent([String].self, forKey: .words) ?? []
            }
        }
        struct Answer: Decodable, Sendable { let items: [Row] }
        let answer: Answer = try await call(.related, ["kind": kind.rawValue, "id": id])
        return answer.items.map { row in
            var item = row.item
            item.away = nil
            return (item, row.words)
        }
    }

    public func recent(_ type: ContinuityType, limit: Int) async throws -> [ContinuityActivity] {
        var items = [ContinuityActivity](), after = ""
        // The service sends at most fifty at once, and an empty page may still have a next one.
        for _ in 0..<10 {
            let page: ContinuityPage = try await call(.recent, ["type": type.rawValue, "limit": min(limit - items.count, 50), "after": after])
            items += page.items.filter { new in !items.contains { $0.id == new.id } }
            guard items.count < limit, let next = page.next, next != after else { break }
            after = next
        }
        return items
    }

    public func review(_ id: String) async throws -> ReviewSession {
        let session: ReviewSession = try await call(.review, ["target": ["kind": "session", "id": id]])
        guard session.version > 0, session.content.isValid(for: session.sources) else { throw ReadingProblem.unreadable }
        return session
    }

    private struct Tasks: Decodable, Sendable { let items: [TaskItem] }

    /// The newest hundred tasks of this account.
    public func tasks() async throws -> [TaskItem] {
        let page: Tasks = try await call(.jobs)
        return page.items
    }

    public func reader(kind: ResourceKind, id: String) async throws -> ReaderDocument {
        let document: ReaderDocument = try await call(.reader, ["kind": kind.rawValue, "id": id])
        guard document.kind == kind, document.id == id else { throw ReadingProblem.unreadable }
        return document
    }

    /// What this person keeps about one item: choices, places, a remark and exact marks.
    public func personal(kind: ResourceKind, id: String) async throws -> PersonalState {
        try await call(.personal, ["target": ["kind": kind.rawValue, "id": id]])
    }

    /// Notes made on an earlier text of an article.
    public func earlier(id: String) async throws -> EarlierNotes {
        try await call(.earlier, ["kind": "doc", "id": id])
    }

    /// What a report quotes, in the order of its numbers. A long list comes in parts.
    public func report(_ id: String) async throws -> ReportOrigin {
        var all: ReportOrigin = try await call(.report, ["id": id])
        guard all.id == id else { throw ReadingProblem.unreadable }
        var pages = 0
        while let next = all.next {
            pages += 1
            guard pages < 500 else { throw ReadingProblem.unreadable }
            let more: ReportOrigin = try await call(.report, ["id": id, "after": next])
            guard more.id == id, more.rev == all.rev else { throw ReadingProblem.refused(status: 409, reason: "revision_conflict") }
            guard !more.sources.isEmpty, more.next ?? .max > next else { throw ReadingProblem.unreadable }
            all = all.followed(by: more)
        }
        return all
    }

    /// The article as it is stored, for changing it. `reader` may write some characters in another way.
    public func content(_ id: String) async throws -> DocumentContent {
        let content: DocumentContent = try await call(.read, ["id": id])
        guard content.id == id, content.body != nil else { throw ReadingProblem.unreadable }
        return content
    }

    /// What another device of this person handed over. The service checks the access again.
    public func resolve(_ handoff: SparkHandoffPayload) async throws -> HandoffResolution { try await call(.resolve, ["ref": handoff.ref]) }

    /// The revisions of those articles that this person may still read. Archived ones are missing too.
    public func versions(_ ids: [String]) async throws -> [String: Int] {
        var all = [String: Int]()
        for start in stride(from: 0, to: ids.count, by: 500) {
            let part: [String: Int] = try await call(.versions, ["ids": Array(ids[start..<min(start + 500, ids.count)])])
            all.merge(part) { $1 }
        }
        return all
    }

    private struct Pulled: Decodable, Sendable {
        let items: [DocumentContent]
        let next: String?
    }

    /// Everything of this person that lies in the trash. The service only lists it together with the rest, without the texts.
    public func archived(by member: String) async throws -> [DocumentContent] {
        var found = [DocumentContent](), after = ""
        for _ in 0..<10_000 {
            let page: Pulled = try await call(.pull, ["after": after])
            found += page.items.filter { $0.archived && $0.owner == member }
            guard let next = page.next, next > after else { return found }
            after = next
        }
        throw ReadingProblem.unreadable
    }

    // MARK: Research

    private struct Listed<Item: Decodable & Sendable>: Decodable, Sendable {
        let items: [Item]
        let next: String?
    }

    private func all<Item: Decodable & Sendable>(_ operation: Operation) async throws -> [Item] {
        var found = [Item](), after = ""
        while true {
            let page: Listed<Item> = try await call(operation, ["after": after])
            found += page.items
            guard let next = page.next else { return found }
            guard next > after else { throw ReadingProblem.unreadable }
            after = next
        }
    }

    /// The projects that this person takes part in and that are not archived.
    public func researchProjects() async throws -> [ResearchProject] { try await all(.projects) }
    public func researchAgenda() async throws -> [ResearchAgenda] { try await all(.agenda) }

    /// Every version of the records after `since`. `view` is the one of the last answer, when there was one.
    public func research(_ id: String, since: Int, after: Int?, view: String?) async throws -> (page: ResearchPage, records: [InvestmentRecord]) {
        var payload: [String: Any] = ["id": id, "since": since]
        if let after { payload["after"] = after }
        if let view { payload["view"] = view }
        let page: ResearchPage = try await call(.project, payload)
        guard page.project.id == id else { throw ReadingProblem.unreadable }
        return (page, page.records.map(\.slim))
    }

    public func researchText(_ project: String, material: String) async throws -> ResearchText {
        let text: ResearchText = try await call(.material, ["id": project, "material": material])
        guard text.id == material else { throw ReadingProblem.unreadable }
        return text
    }

    /// Attachments whose content matches the digest the service names. Others are left out and counted.
    public func attachments(of id: String, revision: Int) async throws -> (files: [String: Data], damaged: Int) {
        if let files { return try await files(id, revision) }
        let document: DocumentContent = try await call(.read, ["id": id])
        guard document.id == id, document.rev == revision, !document.archived else {
            throw ReadingProblem.refused(status: 409, reason: "revision_conflict")
        }
        var files = [String: Data](), damaged = 0
        for item in document.attachments ?? [] {
            if let data = Data(base64Encoded: item.data), SparkTransport.fingerprint(data) == item.sha256 {
                files[item.name] = data
            } else {
                damaged += 1
            }
        }
        return (files, damaged)
    }
}
