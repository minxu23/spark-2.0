import Foundation

/// What `contracts/api/书架列表与简报.md` describes. A missing or unknown version switches everything off.
public struct LibraryCapabilities: Codable, Sendable, Equatable {
    public let version: Int
    public let labels, filters, lists, brief, related: Bool
    /// It says when this device was here before, and how large its materials are.
    public let visits, sizes: Bool

    private enum CodingKeys: String, CodingKey { case version, labels, filters, lists, brief, related, visits, sizes }

    public init(from decoder: Decoder) throws {
        let fields = try? decoder.container(keyedBy: CodingKeys.self)
        let version = (try? fields?.decode(Int.self, forKey: .version)) ?? 0
        func flag(_ key: CodingKeys) -> Bool { version == 1 && (try? fields?.decode(Bool.self, forKey: key)) == true }
        self.version = version
        (labels, filters, lists, brief, related) = (flag(.labels), flag(.filters), flag(.lists), flag(.brief), flag(.related))
        (visits, sizes) = (flag(.visits), flag(.sizes))
    }
}

public struct ShelfFilter: Hashable, Sendable {
    public enum Owned: String, Sendable { case all = "", mine, others }
    public enum Collected: String, Sendable {
        case all = "", starred, later, unread, notes
        /// What was opened last. It is made on the phone, so no service hears of it.
        case recent
        /// What others share with the person. Only the lists of a phone know it, which hold what a service has.
        case shared
        /// The person's own articles on the service, whether this phone has them too or not. Only the lists of a phone know it.
        case cloud
    }

    /// The category name the service uses for materials without one.
    public static let uncategorized = "none"

    public var category: String
    public var source: String
    public var owned: Owned
    public var list: Collected
    /// The rule of articles that stand as one row, in the words of the phone that made it. No service knows it, so only the lists of that phone use it.
    public var fold: String

    public init(category: String = "", source: String = "", owned: Owned = .all, list: Collected = .all, fold: String = "") {
        (self.category, self.source, self.owned, self.list, self.fold) = (category, source, owned, list, fold)
    }

    /// Only what is chosen, because an older service would ignore a filter and send everything.
    var payload: [String: Any] {
        ["category": category, "source": source, "owned": owned.rawValue, "list": [.recent, .shared, .cloud].contains(list) ? "" : list.rawValue, "fold": fold].filter { !$0.value.isEmpty }
    }
}

/// How a list is sorted. A service sends the newest first and knows no other way.
public enum ShelfOrder: String, Sendable, CaseIterable { case newest, oldest, published, name, unread }

public struct ShelfFacets: Codable, Sendable, Equatable {
    public struct Count: Codable, Sendable, Equatable {
        public let name: String
        public let count: Int
        /// Only the library of a phone counts these.
        public private(set) var unread: Int?
    }
    public struct Lists: Codable, Sendable, Equatable {
        public let starred, later, unread, notes: Int
        /// The same.
        public private(set) var shared: Int?
    }

    public let total, mine: Int
    public let categories, sources: [Count]
    public let lists: Lists?
}

public struct DailyBrief: Codable, Sendable, Equatable {
    public let today, total, unread: Int
    public let items: [ShelfItem]
    /// A finished brief that the person wrote or generated today.
    public let edition: ShelfItem?

    public init(today: Int, total: Int, unread: Int, items: [ShelfItem], edition: ShelfItem?) {
        (self.today, self.total, self.unread, self.items, self.edition) = (today, total, unread, items, edition)
    }
}

public struct TaskItem: Codable, Sendable, Equatable, Identifiable {
    public struct Execution: Codable, Sendable, Equatable {
        public let location, waitReason: String
        public let actions: [String]
    }

    public let id, state, stage: String
    public let created: Int
    public let updated: Int?
    public let title, video: String?
    public let execution: Execution?
    /// The manuscript is finished, and the person's model can still write its summary.
    public var canSummarize: Bool? = nil

    public var canRead: Bool { state == "done" && execution?.actions.contains("reader") == true }
}
