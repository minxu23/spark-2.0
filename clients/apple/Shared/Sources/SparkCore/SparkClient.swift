import Foundation

private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

private struct ServerErrorEnvelope: Decodable {
    let error: String?
}

public struct SparkV1Client: Sendable {
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    private static let maxRequestBytes = 16 * 1024 * 1024
    private static let maxResponseBytes = 64 * 1024 * 1024

    public let endpoint: URL
    private let token: String
    private let transport: Transport

    public init(address: String, token: String, transport: @escaping Transport = SparkV1Client.transmit) throws {
        let url = try Self.validateEndpoint(address)
        guard token.wholeMatch(of: /[a-zA-Z0-9_-]{32,128}/) != nil else {
            throw ServiceFailure(statusCode: 400, serverError: "invalid_credential")
        }
        self.endpoint = url
        self.token = token
        self.transport = transport
    }

    public static func validateEndpoint(_ address: String) throws -> URL {
        guard let parts = URLComponents(string: address),
              let host = parts.host, !host.isEmpty,
              parts.user == nil,
              parts.password == nil,
              parts.query == nil,
              parts.fragment == nil,
              ["", "/"].contains(parts.path),
              parts.scheme == "https" || (parts.scheme == "http" && host == "127.0.0.1"),
              let url = parts.url
        else {
            throw ServiceFailure(statusCode: 400, serverError: "invalid_endpoint")
        }
        return url
    }

    public static func transmit(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        // `read` carries every attachment as base64, about 14 MB, which takes a while on a slow line.
        config.timeoutIntervalForResource = request.url?.lastPathComponent == "read" ? 180 : 30
        let session = URLSession(configuration: config, delegate: NoRedirectDelegate(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        return try await session.data(for: request)
    }

    public static func redeem(
        address: String,
        pairingCode: String,
        label: String,
        transport: @escaping Transport = SparkV1Client.transmit
    ) async throws -> RedeemedDevice {
        let endpoint = try validateEndpoint(address)
        guard pairingCode.wholeMatch(of: /[a-zA-Z0-9_-]{32,128}/) != nil,
              !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              label.count <= 60
        else {
            throw ServiceFailure(statusCode: 400, serverError: "invalid_pairing")
        }
        return try await send(
            endpoint: endpoint,
            bearer: pairingCode,
            operation: "redeem",
            payload: ["label": label],
            transport: transport
        )
    }

    private static func send<T: Decodable & Sendable>(
        endpoint: URL,
        bearer: String,
        operation: String,
        payload: [String: Any],
        transport: Transport
    ) async throws -> T {
        var request = URLRequest(url: endpoint.appending(path: "v1").appending(path: operation))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer " + bearer, forHTTPHeaderField: "Authorization")
        request.setValue("SparkCore/1.0", forHTTPHeaderField: "User-Agent")
        let body = try JSONSerialization.data(withJSONObject: payload, options: .withoutEscapingSlashes)
        guard body.count <= maxRequestBytes else {
            throw ServiceFailure(statusCode: 413, serverError: "request_too_large")
        }
        request.httpBody = body
        let (bytes, response) = try await transport(request)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else {
            throw ServiceFailure(statusCode: 0, serverError: "invalid_response")
        }
        guard http.statusCode == 200 else {
            let reason = (try? JSONDecoder().decode(ServerErrorEnvelope.self, from: bytes))?.error
            throw ServiceFailure(statusCode: http.statusCode, serverError: reason)
        }
        guard bytes.count < maxResponseBytes else {
            throw ServiceFailure(statusCode: 413, serverError: "response_too_large")
        }
        return try JSONDecoder().decode(T.self, from: bytes)
    }

    public func call<T: Decodable & Sendable>(_ operation: String, _ payload: [String: Any] = [:]) async throws -> T {
        try await Self.send(
            endpoint: endpoint,
            bearer: token,
            operation: operation,
            payload: payload,
            transport: transport
        )
    }

    public func capabilities() async throws -> Capabilities {
        let info: Capabilities = try await call("capabilities")
        guard info.version == 1, info.parsedService != nil else {
            throw ServiceFailure(statusCode: 400, serverError: "unsupported_version")
        }
        return info
    }

    public func pair() async throws -> PairingReceipt {
        try await call("pair")
    }

    public func devices() async throws -> [PairedDevice] {
        let list: PairedDeviceList = try await call("devices")
        return list.items
    }

    public func unpair(id: String) async throws -> UnpairReceipt {
        try await call("unpair", ["id": id])
    }

    public func shelf(query: String = "", today: Int = 0, after: String = "") async throws -> ShelfPage {
        try await call("shelf", ["query": query, "today": today, "after": after])
    }

    public func reader(kind: ResourceKind, id: String) async throws -> ReaderDocument {
        try await call("reader", ["kind": kind.rawValue, "id": id])
    }

    public func readingSave(
        kind: ResourceKind,
        id: String,
        rev: SourceRevision,
        version: ReadingStateVersion,
        section: ReadingSection,
        paragraph: Int,
        marks: [ReadingMark]
    ) async throws -> ReadingSaveReceipt {
        let serializedMarks = marks.map { mark -> [String: Any] in
            ["section": mark.section.rawValue, "paragraph": mark.paragraph, "note": mark.note]
        }
        return try await call("reading_save", [
            "kind": kind.rawValue,
            "id": id,
            "rev": rev.rawValue,
            "version": version.rawValue,
            "section": section.rawValue,
            "paragraph": paragraph,
            "marks": serializedMarks
        ])
    }

    public func continuityList(
        type: ContinuityType,
        after: String = "",
        limit: Int = 20
    ) async throws -> ContinuityPage {
        try await call("continuity_list", [
            "type": type.rawValue,
            "after": after,
            "limit": limit
        ])
    }

    public func personalGet(target: ContinuityTarget) async throws -> PersonalState {
        try await call("personal_get", ["target": Self.encodeTarget(target)])
    }

    public func personalPatch(
        target: ContinuityTarget,
        sourceRev: SourceRevision? = nil,
        baseVersion: PersonalStateVersion,
        request: String,
        set fields: PersonalFields? = nil,
        remove: [String] = []
    ) async throws -> PersonalPatchReceipt {
        var payload: [String: Any] = [
            "target": Self.encodeTarget(target),
            "baseVersion": baseVersion.rawValue,
            "request": request
        ]
        if let sourceRev {
            payload["sourceRev"] = sourceRev.rawValue
        }
        if let fields {
            let encoded = try JSONEncoder().encode(fields)
            if let object = try JSONSerialization.jsonObject(with: encoded) as? [String: Any], !object.isEmpty {
                payload["set"] = object
            }
        }
        if !remove.isEmpty {
            payload["remove"] = remove
        }
        return try await call("personal_patch", payload)
    }

    public func reviewGet(id: String) async throws -> ReviewSession {
        let session: ReviewSession = try await call("review_get", ["target": Self.encodeTarget(.session(id: id))])
        guard session.version > 0, session.content.isValid(for: session.sources) else {
            throw ServiceFailure(statusCode: 0, serverError: "invalid_review_response")
        }
        return session
    }

    public func reviewSave(
        id: String,
        baseVersion: ReviewSessionVersion,
        request: String,
        sources: [ReviewSource],
        content: ReviewContent
    ) async throws -> ReviewSaveReceipt {
        guard SparkText.hasVisibleText(id), SparkText.hasVisibleText(request),
              baseVersion.rawValue >= 0, content.isValid(for: sources) else {
            throw ServiceFailure(statusCode: 400, serverError: "invalid_review")
        }
        let encoder = JSONEncoder()
        return try await call("review_save", [
            "target": Self.encodeTarget(.session(id: id)),
            "baseVersion": baseVersion.rawValue,
            "request": request,
            "sources": try JSONSerialization.jsonObject(with: encoder.encode(sources)),
            "content": try JSONSerialization.jsonObject(with: encoder.encode(content))
        ])
    }

    public func reviewDelete(
        id: String,
        baseVersion: ReviewSessionVersion,
        request: String
    ) async throws -> ReviewDeleteReceipt {
        try await call("review_delete", [
            "target": Self.encodeTarget(.session(id: id)),
            "baseVersion": baseVersion.rawValue,
            "request": request
        ])
    }

    public func handoffIssue(
        type: ContinuityType,
        target: ContinuityTarget,
        stateVersion: Int,
        sourceRev: SourceRevision? = nil
    ) async throws -> HandoffReceipt {
        var payload: [String: Any] = [
            "type": type.rawValue,
            "target": Self.encodeTarget(target),
            "stateVersion": stateVersion
        ]
        if let sourceRev {
            payload["sourceRev"] = sourceRev.rawValue
        }
        return try await call("handoff_issue", payload)
    }

    public func handoffResolve(ref: String) async throws -> HandoffResolution {
        try await call("handoff_resolve", ["ref": ref])
    }

    private static func encodeTarget(_ target: ContinuityTarget) -> [String: Any] {
        var encoded: [String: Any] = ["kind": target.kind]
        if let id = target.id {
            encoded["id"] = id
        }
        return encoded
    }
}
