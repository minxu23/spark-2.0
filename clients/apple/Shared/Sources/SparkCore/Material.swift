import Foundation

/// The boundary between 书架, which manages the material, and 复盘, which makes something new out of it.
/// 复盘 knows a piece of material only by what stands here, so the same research runs on a Mac, with Team and in Cloud.
/// The values are written down in `contracts/formats/material.json`.
public enum MaterialPermission: String, Codable, Sendable, CaseIterable {
    /// May be given to a model outside of this device, once the person has confirmed it.
    case cloudModel
    /// May only be worked on where it lies.
    case localOnly
    case readOnly
}

public enum MaterialHealth: String, Codable, Sendable, CaseIterable {
    case normal
    /// Only a part of the original is there.
    case limited
    /// Not to be quoted until somebody has looked at it.
    case withheld
}

public struct Material: Codable, Sendable, Equatable, Identifiable {
    /// The same on every device: the `spark_id` of the file, or its name in this library when it has none.
    public let id: String
    /// The name that the library which holds it uses.
    public let local: String
    public let title, kind: String
    /// 「资料分类」. Nil when the file does not say.
    public let materialClass: String?
    public let paths: [String]
    public let permission: MaterialPermission
    public let health: MaterialHealth
    /// Changes with the text and with nothing else. The same value as `ResearchEvidence.Source.revision`.
    public let revision: String

    public init(id: String, local: String, title: String, kind: String, materialClass: String?, paths: [String],
                permission: MaterialPermission, health: MaterialHealth, revision: String) {
        (self.id, self.local, self.title, self.kind, self.materialClass) = (id, local, title, kind, materialClass)
        (self.paths, self.permission, self.health, self.revision) = (paths, permission, health, revision)
    }

    /// Whether research may use it at all.
    public var isOpen: Bool { permission != .readOnly && health != .withheld }
}

public struct MaterialChange: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case added, revised, removed
        /// It is still there, but research may no longer use it. Or it may again, which also holds for one that had been away.
        case withdrawn, granted
    }
    public let sequence: Int64
    public let material: String
    public let kind: Kind
    /// Nil for one that is gone.
    public let revision: String?
    /// Seconds since 1970.
    public let at: Int64

    public init(sequence: Int64, material: String, kind: Kind, revision: String?, at: Int64) {
        (self.sequence, self.material, self.kind, self.revision, self.at) = (sequence, material, kind, revision, at)
    }
}

/// How far somebody has read the changes. `epoch` names one life of the directory: after it was made anew, older places mean nothing.
public struct MaterialCursor: Codable, Sendable, Equatable {
    public let epoch: String
    public let sequence: Int64
    public init(epoch: String, sequence: Int64) { (self.epoch, self.sequence) = (epoch, sequence) }
}

public struct MaterialChanges: Codable, Sendable, Equatable {
    public let changes: [MaterialChange]
    /// From here the next call goes on.
    public let next: MaterialCursor
    public let hasMore: Bool
    /// The cursor was of another life of the directory, so what changed in between is unknown: look at everything once.
    public let isReset: Bool
    public init(changes: [MaterialChange], next: MaterialCursor, hasMore: Bool, isReset: Bool) {
        (self.changes, self.next, self.hasMore, self.isReset) = (changes, next, hasMore, isReset)
    }
}

/// A result of research, to be put on the shelf as something new. It never replaces a file.
public struct MaterialResult: Codable, Sendable, Equatable {
    public struct Source: Codable, Sendable, Equatable {
        public let material, revision: String
        public init(material: String, revision: String) { (self.material, self.revision) = (material, revision) }
    }
    /// The same for a second attempt, which then adds nothing.
    public let id: UUID
    public let title, markdown: String
    public let sources: [Source]
    /// What made it, as `claude-sonnet-5-6`. Empty for a result without a model.
    public let model: String
    /// Seconds since 1970.
    public let at: Int64
    public init(id: UUID, title: String, markdown: String, sources: [Source], model: String, at: Int64) {
        (self.id, self.title, self.markdown, self.sources, self.model, self.at) = (id, title, markdown, sources, model, at)
    }
}

/// What 复盘 may ask of a library. This Mac, Team and Cloud each answer it in their own way.
public protocol MaterialLibrary: Sendable {
    /// The text of exactly this version. Nil when there is another one by now, when it is gone, or when its use is not permitted.
    func paragraphs(of material: String, revision: String) async throws -> [String]?
    /// With nil the answer is only where the changes stand now.
    func changes(after cursor: MaterialCursor?, limit: Int) async throws -> MaterialChanges
    /// Answers the name of the new piece of material.
    func add(_ result: MaterialResult) async throws -> String
}
