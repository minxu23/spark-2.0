import Foundation

public struct ReviewSessionVersion: RawRepresentable, Hashable, Sendable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }
}

public struct ReviewSource: Codable, Equatable, Sendable {
    public let kind: ResourceKind
    public let id: String
    public let rev: Int
    public let section: ReadingSection
    public let paragraph: Int
    public let quote: String

    public init(kind: ResourceKind, id: String, rev: Int, section: ReadingSection, paragraph: Int, quote: String) {
        self.kind = kind
        self.id = id
        self.rev = rev
        self.section = section
        self.paragraph = paragraph
        self.quote = quote
    }

    public func locate(in document: ReaderDocument, space: SpaceIdentity) -> NavigationRestoreState? {
        guard kind == document.kind, id == document.id, rev == document.rev else { return nil }
        let paragraphs = SparkText.paragraphs(section == .body ? document.body : document.summary)
        guard paragraphs.indices.contains(paragraph),
              SparkText.nfc(paragraphs[paragraph]) == SparkText.nfc(quote) else { return nil }
        return NavigationRestoreState(
            space: space,
            material: MaterialKey(space: space, kind: kind, id: id),
            section: section,
            paragraph: paragraph
        )
    }
}

public struct ReviewMessage: Codable, Equatable, Sendable, Identifiable {
    public enum Role: String, Codable, Sendable {
        case user, assistant
    }

    public let id: String
    public let role: Role
    public let text: String
    public let sourceIndices: [Int]

    public init(id: String, role: Role, text: String, sourceIndices: [Int]) {
        self.id = id
        self.role = role
        self.text = text
        self.sourceIndices = sourceIndices
    }
}

public struct ReviewContent: Codable, Equatable, Sendable {
    public let title: String
    public let messages: [ReviewMessage]
    public let draft: String?

    /// Pass draft only when the user explicitly elects to sync it.
    public init(title: String, messages: [ReviewMessage], draft: String? = nil) {
        self.title = title
        self.messages = messages
        self.draft = draft
    }

    func isValid(for sources: [ReviewSource]) -> Bool {
        (1...120).contains(title.unicodeScalars.count)
            && title.unicodeScalars.contains { !$0.properties.isWhitespace && $0.value != 0xFEFF }
            && (1...20).contains(sources.count)
            && sources.allSatisfy {
                SparkText.hasVisibleText($0.id) && $0.paragraph >= 0 && SparkText.hasVisibleText($0.quote)
            }
            && messages.allSatisfy { message in
                message.sourceIndices.allSatisfy { sources.indices.contains($0) }
            }
    }
}

public struct ReviewSession: Codable, Equatable, Sendable {
    public let version: Int
    public let sources: [ReviewSource]
    public let content: ReviewContent
    public let confirmedAt: Int

    public var reviewVersion: ReviewSessionVersion { ReviewSessionVersion(rawValue: version) }
}

public struct ReviewSaveReceipt: Codable, Equatable, Sendable {
    public let version: Int
    public let confirmedAt: Int

    public var reviewVersion: ReviewSessionVersion { ReviewSessionVersion(rawValue: version) }
}

public struct ReviewDeleteReceipt: Codable, Equatable, Sendable {
    public let version: Int
    public let deleted: Bool

    public var reviewVersion: ReviewSessionVersion { ReviewSessionVersion(rawValue: version) }
}

public struct RestoredReview: Sendable {
    public let id: String
    public let session: ReviewSession
    /// Indexed in the same order as the session's sources.
    public let locations: [NavigationRestoreState]
}

extension SparkV1Client {
    /// Pass the space and generation captured when the recent item was loaded.
    @MainActor
    public func restoreReview(
        activity: ContinuityActivity,
        in space: SpaceIdentity,
        isCurrent: @MainActor () -> Bool
    ) async throws -> RestoredReview {
        try await checkReviewContext(space, requiresHandoff: false, isCurrent: isCurrent)
        let restored = try await loadReview(
            type: activity.type, target: activity.target, version: activity.stateVersion,
            in: space, isCurrent: isCurrent
        )
        try await checkReviewContext(space, requiresHandoff: false, isCurrent: isCurrent)
        guard isCurrent() else { throw CancellationError() }
        return restored
    }

    @MainActor
    public func restoreReview(
        handoff: SparkHandoffPayload,
        in space: SpaceIdentity,
        isCurrent: @MainActor () -> Bool
    ) async throws -> RestoredReview {
        guard handoff.version == 1, handoff.workspace == space.workspace else {
            throw ServiceFailure(statusCode: 404, serverError: "not_found")
        }
        try await checkReviewContext(space, requiresHandoff: true, isCurrent: isCurrent)
        let resolution = try await handoffResolve(ref: handoff.ref)
        guard Double(resolution.expires) > Date().timeIntervalSince1970 else {
            throw ServiceFailure(statusCode: 404, serverError: "not_found")
        }
        let restored = try await loadReview(
            type: resolution.type, target: resolution.target, version: resolution.stateVersion,
            in: space, isCurrent: isCurrent
        )
        let confirmedResolution = try await handoffResolve(ref: handoff.ref)
        guard isCurrent() else { throw CancellationError() }
        guard confirmedResolution == resolution else {
            throw ServiceFailure(statusCode: 404, serverError: "not_found")
        }
        try await checkReviewContext(space, requiresHandoff: true, isCurrent: isCurrent)
        guard isCurrent() else { throw CancellationError() }
        guard Double(resolution.expires) > Date().timeIntervalSince1970 else {
            throw ServiceFailure(statusCode: 404, serverError: "not_found")
        }
        return restored
    }

    @MainActor
    private func checkReviewContext(
        _ space: SpaceIdentity,
        requiresHandoff: Bool,
        isCurrent: @MainActor () -> Bool
    ) async throws {
        guard isCurrent(), endpoint == space.endpoint else { throw CancellationError() }
        let info = try await capabilities()
        guard isCurrent() else { throw CancellationError() }
        guard info.parsedService == space.service, info.workspace == space.workspace,
              info.member == space.member, info.isActive,
              info.parsedRole == .owner || info.parsedRole == .member else {
            throw ServiceFailure(statusCode: 403, serverError: "forbidden")
        }
        guard let continuity = info.continuity, continuity.supportsReview,
              requiresHandoff ? continuity.supportsHandoff : continuity.supportsRecent else {
            throw ServiceFailure(statusCode: 403, serverError: "capability_disabled")
        }
    }

    @MainActor
    private func loadReview(
        type: ContinuityType,
        target: ContinuityTarget,
        version: Int,
        in space: SpaceIdentity,
        isCurrent: @MainActor () -> Bool
    ) async throws -> RestoredReview {
        guard isCurrent() else { throw CancellationError() }
        guard type == .review, target.kind == "session",
              let id = target.id, SparkText.hasVisibleText(id), version > 0 else {
            throw ServiceFailure(statusCode: 404, serverError: "not_found")
        }
        let session = try await reviewGet(id: id)
        guard isCurrent() else { throw CancellationError() }
        guard session.version == version else {
            throw ServiceFailure(statusCode: 409, serverError: "revision_conflict")
        }
        var locations: [NavigationRestoreState] = []
        var documents: [MaterialKey: ReaderDocument] = [:]
        for source in session.sources {
            let key = MaterialKey(space: space, kind: source.kind, id: source.id)
            let document: ReaderDocument
            if let previous = documents[key] {
                document = previous
            } else {
                document = try await reader(kind: source.kind, id: source.id)
                guard isCurrent() else { throw CancellationError() }
                documents[key] = document
            }
            guard let location = source.locate(in: document, space: space) else {
                throw ServiceFailure(statusCode: 409, serverError: "revision_conflict")
            }
            locations.append(location)
        }
        // review_get revalidates all source revisions and permissions together.
        let confirmedSession = try await reviewGet(id: id)
        guard isCurrent() else { throw CancellationError() }
        guard confirmedSession == session else {
            throw ServiceFailure(statusCode: 409, serverError: "revision_conflict")
        }
        return RestoredReview(id: id, session: session, locations: locations)
    }
}
