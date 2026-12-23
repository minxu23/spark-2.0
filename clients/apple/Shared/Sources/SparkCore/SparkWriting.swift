import Foundation

/// What a phone may change on the service in this release. Every call follows a tap of the person on that very thing.
public actor WritingClient {
    enum Operation: String { case put, preview, submit, pause, resume, cancel, retry }

    public struct Attachment: Sendable {
        public let name: String
        public let data: Data

        public init(name: String, data: Data) { (self.name, self.data) = (name, data) }
    }

    /// The conditions the service names before an episode is processed.
    public struct EpisodeOffer: Decodable, Sendable, Equatable {
        public let video, result, policy: String
        public let allowAudio, paidModel: Bool
        public let modelCost, audioUploadBytes, remaining: Int

        /// Anything that costs money, uploads audio or is seen by others is not offered on a phone.
        public var isFreeAndPrivate: Bool { !paidModel && modelCost == 0 && audioUploadBytes == 0 && result == "private" }
    }

    private struct Written: Decodable { let id: String; let rev: Int }
    private struct Task: Decodable { let id: String }

    private let route: ServiceRoute
    private let token: String
    private let send: SparkTransport.Send

    public init(route: ServiceRoute, token: String, send: @escaping SparkTransport.Send = SparkTransport.send) {
        (self.route, self.token, self.send) = (route, token, send)
    }

    /// Moves on to the next address only when nothing was sent. After `lost` nobody knows whether the service acted.
    private func call<T: Decodable>(_ operation: Operation, _ payload: [String: Any]) async throws -> T {
        for address in route.addresses {
            do {
                let request = try ReadingClient.request(operation.rawValue, at: address, bearer: token, payload: payload)
                let (data, response) = try await send(request, route.certificate, .init(idle: 15, total: operation == .put ? 180 : 30))
                return try ReadingClient.decode(data, response)
            } catch ReadingProblem.unreachable {
                continue
            } catch is CancellationError {
                throw ReadingProblem.lost
            }
        }
        throw ReadingProblem.unreachable
    }

    /// Stores a new private document. The same request with the same content is stored once, however often it is sent.
    public func create(id: String, request: String, title: String, body: String, label: (category: String, source: String)?,
                       attachments: [Attachment]) async throws {
        var payload: [String: Any] = ["id": id, "base": 0, "request": request, "title": title, "body": body]
        if let label { (payload["category"], payload["source"]) = (label.category, label.source) }
        if !attachments.isEmpty {
            payload["attachments"] = attachments.map {
                ["name": $0.name, "data": $0.data.base64EncodedString(), "sha256": SparkTransport.fingerprint($0.data)]
            }
        }
        let written: Written = try await call(.put, payload)
        guard written.id == id, written.rev == 1 else { throw ReadingProblem.unreadable }
    }

    /// Starts nothing. It only asks what would happen.
    public func offer(video: String, allowAudio: Bool) async throws -> EpisodeOffer {
        let offer: EpisodeOffer = try await call(.preview, ["video": video, "allowAudio": allowAudio])
        guard offer.video == video, offer.allowAudio == allowAudio else { throw ReadingProblem.unreadable }
        return offer
    }

    /// Returns the id of the task. The same request starts it once.
    public func submit(request: String, video: String, allowAudio: Bool) async throws -> String {
        let task: Task = try await call(.submit, ["request": request, "video": video, "allowAudio": allowAudio])
        return task.id
    }

    public enum TaskAction: String, Sendable, CaseIterable { case pause, resume, cancel, retry }

    public func act(_ action: TaskAction, on id: String) async throws {
        let operation: Operation = switch action { case .pause: .pause; case .resume: .resume; case .cancel: .cancel; case .retry: .retry }
        let task: Task = try await call(operation, ["id": id])
        guard task.id == id else { throw ReadingProblem.unreadable }
    }
}
