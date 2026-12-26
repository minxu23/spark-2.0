import Foundation

public enum ServiceMode: String, Codable, Sendable, Hashable {
    case team
    case cloud
    /// The person's own Mac, which hands its library to a phone or tablet of the same person.
    case personal
}

public enum ResourceKind: String, Codable, Sendable, Hashable {
    case doc
    case job
}

public enum ServiceRole: String, Codable, Sendable, Hashable {
    case owner
    case member
    case guest
}

public struct SpaceIdentity: Hashable, Codable, Sendable {
    public let endpoint: URL
    public let service: ServiceMode
    public let workspace: String
    public let member: String

    public init(endpoint: URL, service: ServiceMode, workspace: String, member: String) {
        self.endpoint = endpoint
        self.service = service
        self.workspace = workspace
        self.member = member
    }
}

public struct MaterialKey: Hashable, Codable, Sendable {
    public let space: SpaceIdentity
    public let kind: ResourceKind
    public let id: String

    public init(space: SpaceIdentity, kind: ResourceKind, id: String) {
        self.space = space
        self.kind = kind
        self.id = id
    }
}

/// Guards async callbacks against applying late responses after account switch or disconnect.
public struct SessionGeneration: Hashable, Sendable {
    public let token: UUID

    public init(token: UUID = UUID()) {
        self.token = token
    }

    public func matches(_ other: SessionGeneration) -> Bool {
        token == other.token
    }
}

/// Strongly typed revision wrappers prevent mixing reader, reading state, personal state,
/// task control, and document write base revisions even when their numeric values match.
public struct SourceRevision: Hashable, Codable, Sendable, Comparable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public static func < (lhs: SourceRevision, rhs: SourceRevision) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

public struct ReadingStateVersion: Hashable, Codable, Sendable, Comparable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public static func < (lhs: ReadingStateVersion, rhs: ReadingStateVersion) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

public struct PersonalStateVersion: Hashable, Codable, Sendable, Comparable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public static func < (lhs: PersonalStateVersion, rhs: PersonalStateVersion) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

public struct TaskRevision: Hashable, Codable, Sendable, Comparable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public static func < (lhs: TaskRevision, rhs: TaskRevision) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

public struct DocumentWriteBase: Hashable, Codable, Sendable, Comparable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public static func < (lhs: DocumentWriteBase, rhs: DocumentWriteBase) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}
