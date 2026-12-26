import Foundation

/// One research project as the lists of a service show it. The rules are in `contracts/api/投资研究.md`.
public struct ResearchProject: Decodable, Equatable, Identifiable, Sendable {
    public let id, kind, state, lead, access: String
    public let rev, seq, updated: Int
    public let readonly: Bool
    public let data: InvestmentValue

    public var name: String { data.text("name") }
    /// Whether this person may change it now. The service decides again.
    public var isOpen: Bool { state == "active" && !readonly && access != "read" }
}

/// Something that waits for a person since `date`.
public struct ResearchDue: Decodable, Equatable, Sendable {
    public let key, date, type, id: String
    public let label: String?
}

/// What one project asks for today.
public struct ResearchAgenda: Decodable, Equatable, Identifiable, Sendable {
    public let id, name: String
    public let due: [ResearchDue]

    public init(id: String, name: String, due: [ResearchDue]) { (self.id, self.name, self.due) = (id, name, due) }

    /// The judgements to look at again. The one that has waited longest comes first.
    public var reviews: [ResearchDue] { due.filter { $0.type == "thesis" }.sorted { ($0.date, $0.id) < ($1.date, $1.id) } }
}

public struct ResearchMaterial: Decodable, Equatable, Identifiable, Sendable {
    public let id, digest, title: String
    /// False when it was withdrawn, or when it was written from something that was.
    public let readable: Bool
    /// What stays of a withdrawn text, by the evidence that quotes it.
    public let excerpts: [String: String]?
}

/// The text of a material as it was when it was put into the project.
public struct ResearchText: Decodable, Equatable, Sendable {
    public let id, title, body, summary: String
}

/// One answer to `investment_get`. Only the last one of a long history carries what stands below `reset`.
public struct ResearchPage: Decodable, Sendable {
    public struct Member: Decodable, Sendable {
        public let member: String
        public let name: String?
        public let active: Bool?
    }

    public let project: ResearchProject
    public let records: [InvestmentRecord]
    public let next: Int?
    /// Changes when something older looks different to this person.
    public let view: String?
    /// The records start from the beginning, whatever was asked for.
    public let reset: Bool?
    public let members: [Member]?
    public let materials: [ResearchMaterial]?
    public let today: String?
    public let due: [ResearchDue]?
    /// Figures whose material this person may not see.
    public let locked: [String]?
    /// Records that two devices changed before they saw each other's change. Only the library of a phone names them.
    public let conflicts: [[InvestmentRecord]]?
    public let overtaken: [ResearchOvertaken]?
}

/// A change that the phone or the Mac made to a record while the other made later ones, so that it no longer shows.
public struct ResearchOvertaken: Codable, Equatable, Sendable {
    public let lost, current: InvestmentRecord
    public let lostOnMac: Bool
    public init(lost: InvestmentRecord, current: InvestmentRecord, lostOnMac: Bool) { (self.lost, self.current, self.lostOnMac) = (lost, current, lostOnMac) }
}

/// A change of one record. `base` is the version that it was made from, or 0 for a new one.
public struct ResearchChange: Equatable, Sendable {
    public let type, id: String
    public let base: Int
    public let data: InvestmentValue

    public init(type: String, id: String = UUID().uuidString, base: Int = 0, data: InvestmentValue) { (self.type, self.id, self.base, self.data) = (type, id, base, data) }
}

extension InvestmentRecord {
    /// What a phone shows. Of the others it only counts the changes, and some hold a copy of the whole project.
    private static let shown: Set = ["thesis", "evidence", "link", "task", "metric", "observation", "decision", "event", "report"]

    var slim: InvestmentRecord {
        data == nil || Self.shown.contains(type) ? self : InvestmentRecord(type: type, id: id, rev: rev, at: at, author: author, seq: seq, data: .object([:]))
    }
}

extension InvestmentValue {
    /// For `JSONSerialization`.
    var json: Any {
        switch self {
        case .null: NSNull()
        case .bool(let value): value
        case .int(let value): value
        case .number(let value): value
        case .text(let value): value
        case .list(let values): values.map(\.json)
        case .object(let fields): fields.mapValues(\.json)
        }
    }
}
