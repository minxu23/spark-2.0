import Foundation

/// A piece of research as it is handed to whoever carries it out: this Mac, Team or Cloud. The formats are in `contracts/formats/research-task.json`.
/// Nothing is sent with it. The material is named, and read through `MaterialLibrary` by the one who does the work.
public struct ResearchTask: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable, CaseIterable { case topic, tracking }
    public enum Place: String, Codable, Sendable, CaseIterable { case mac, team, cloud }

    /// Whose material and whose right. A task never reaches beyond one space.
    public struct Scope: Codable, Sendable, Equatable {
        public let space, member: String
        public let materials: [MaterialResult.Source]
        public init(space: String, member: String, materials: [MaterialResult.Source]) { (self.space, self.member, self.materials) = (space, member, materials) }
    }

    /// What the person agreed to. Without it nothing runs that costs money.
    public struct Consent: Codable, Sendable, Equatable {
        public let usesCloudModel: Bool
        /// In millionths of a US dollar. 0 allows no paid call.
        public let limit: Int64
        /// Seconds since 1970. After it the person is asked again.
        public let until: Int64
        public init(usesCloudModel: Bool, limit: Int64, until: Int64) { (self.usesCloudModel, self.limit, self.until) = (usesCloudModel, limit, until) }
    }

    /// The same for a second attempt, so that a lost answer starts nothing twice.
    public let id: UUID
    public let kind: Kind
    public let question: String
    public let place: Place
    public let scope: Scope
    public let consent: Consent?

    public init(id: UUID, kind: Kind, question: String, place: Place, scope: Scope, consent: Consent?) {
        (self.id, self.kind, self.question, self.place, self.scope, self.consent) = (id, kind, question, place, scope, consent)
    }

    public enum Refusal: String, Codable, Sendable, CaseIterable, Error {
        /// Somebody else asks, or for another space.
        case stranger
        /// Some of the material is gone, or its use is not permitted.
        case material
        /// It lies on this device and may not leave it.
        case localOnly
        /// No consent, an old one, or none for a model outside.
        case consent
    }

    /// Asked again before every step that reads material or costs money. `library` is the material of `space` that `member` may use, by its name.
    public func refusal(space: String, member: String, library: [String: Material], usesCloudModel: Bool, at now: Int64) -> Refusal? {
        guard scope.space == space, scope.member == member else { return .stranger }
        for source in scope.materials {
            guard let material = library[source.material], material.revision == source.revision, material.isOpen else { return .material }
            guard material.permission == .cloudModel || place == .mac && !usesCloudModel else { return .localOnly }
        }
        if usesCloudModel || place != .mac {
            guard let consent, consent.usesCloudModel || !usesCloudModel, consent.until > now else { return .consent }
        }
        return nil
    }
}

/// How far a task is. It names no title and no text, because it may be shown where the material is not.
public struct ResearchProgress: Codable, Sendable, Equatable {
    public enum State: String, Codable, Sendable, CaseIterable { case waiting, running, paused, refused, failed, finished }
    public let task: UUID
    /// Goes up with every report. An older one that arrives later is passed over.
    public let number: Int
    public let state: State
    public let done, all: Int
    /// In millionths of a US dollar.
    public let spent: Int64
    public let refusal: ResearchTask.Refusal?
    /// The name of the result on the shelf, once there is one.
    public let result: String?
    public let at: Int64

    public init(task: UUID, number: Int, state: State, done: Int, all: Int, spent: Int64, refusal: ResearchTask.Refusal?, result: String?, at: Int64) {
        (self.task, self.number, self.state, self.done, self.all) = (task, number, state, done, all)
        (self.spent, self.refusal, self.result, self.at) = (spent, refusal, result, at)
    }

    public func follows(_ earlier: ResearchProgress?) -> Bool {
        guard let earlier else { return true }
        return earlier.task == task && number > earlier.number && earlier.state != .finished
    }
}

/// Who carries research out. The Mac does it itself. Team and Cloud get the same three questions.
public protocol ResearchPlace: Sendable {
    func start(_ task: ResearchTask) async throws -> ResearchProgress
    func progress(of task: UUID) async throws -> ResearchProgress?
    func stop(_ task: UUID) async throws
}
