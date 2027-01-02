import Foundation

public struct ContinuityCapabilities: Codable, Sendable, Equatable {
    public let version: Int
    public let recent: Bool
    public let personal: Bool
    public let exactMarks: Bool
    public let review: Bool
    public let handoff: Bool

    public init(version: Int = 1, recent: Bool, personal: Bool, exactMarks: Bool, review: Bool, handoff: Bool) {
        self.version = version
        self.recent = recent
        self.personal = personal
        self.exactMarks = exactMarks
        self.review = review
        self.handoff = handoff
    }

    private enum CodingKeys: String, CodingKey {
        case version, recent, personal, exactMarks, review, handoff
    }

    public init(from decoder: Decoder) throws {
        let fields = try? decoder.container(keyedBy: CodingKeys.self)
        version = (try? fields?.decode(Int.self, forKey: .version)) ?? 0
        recent = (try? fields?.decode(Bool.self, forKey: .recent)) == true
        personal = (try? fields?.decode(Bool.self, forKey: .personal)) == true
        exactMarks = (try? fields?.decode(Bool.self, forKey: .exactMarks)) == true
        review = (try? fields?.decode(Bool.self, forKey: .review)) == true
        handoff = (try? fields?.decode(Bool.self, forKey: .handoff)) == true
    }

    public var isSupported: Bool { version == 1 }
    public var supportsRecent: Bool { isSupported && recent }
    public var supportsPersonal: Bool { isSupported && personal }
    public var supportsExactMarks: Bool { isSupported && exactMarks }
    public var supportsReview: Bool { isSupported && review }
    public var supportsHandoff: Bool { isSupported && handoff }
}

public struct EpisodeTerms: Codable, Sendable, Equatable {
    public let paidModel: Bool
    public let modelCost: Int
    public let audioUploadBytes: Int
    public let result: String
    public let payer, model: String?

    public init(paidModel: Bool, modelCost: Int, audioUploadBytes: Int, result: String, payer: String? = nil, model: String? = nil) {
        (self.payer, self.model) = (payer, model)
        self.paidModel = paidModel
        self.modelCost = modelCost
        self.audioUploadBytes = audioUploadBytes
        self.result = result
    }

    /// The model that the person chose and pays for directly.
    public var ownModel: String? { paidModel && payer == "member" && model?.isEmpty == false ? model : nil }

    public var isLocalFreePrivate: Bool {
        !paidModel && modelCost == 0 && audioUploadBytes == 0 && result == "private"
    }
}

public struct Capabilities: Codable, Sendable, Equatable {
    public let version: Int
    public let workspace: String
    public let service: String
    public let member: String
    public let role: String
    public let paired: Bool
    public let episode: Bool
    public let quota: Int?
    public let remaining: Int
    public let reading: Bool?
    public let taskExecution: Bool?
    /// True where each member chooses and pays for their own model.
    public let articleEdition: Bool?
    public let episodeTerms: EpisodeTerms?
    public let subscriptionSources: Bool?
    public let subscriptionAutomation: Bool?
    public let jobBatch: Bool?
    public let jobPause: Bool?
    public let accountSelfService: Bool?
    public let publicationHistory: Bool?
    public let deletionState: String?
    public let deletionDueAt: Int?
    public let continuity: ContinuityCapabilities?
    public let library: LibraryCapabilities?
    public let readingEarlier: Bool?
    public let reports: ReportCapabilities?
    public let investment: ResearchCapability?

    public var parsedService: ServiceMode? { ServiceMode(rawValue: service) }
    public var parsedRole: ServiceRole? { ServiceRole(rawValue: role) }
    public var isActive: Bool { deletionState == nil || deletionState == "active" }

    /// The same person in the same space with the same abilities. How much is left of a quota does not count.
    public func allowsTheSame(as other: Capabilities) -> Bool {
        (workspace, service, member, role, paired, episode) == (other.workspace, other.service, other.member, other.role, other.paired, other.episode)
            && (reading, taskExecution, deletionState, readingEarlier) == (other.reading, other.taskExecution, other.deletionState, other.readingEarlier)
            && (continuity, library, reports) == (other.continuity, other.library, other.reports)
            && investment == other.investment
    }
}

public struct ResearchCapability: Codable, Sendable, Equatable {
    /// Whether a paired phone may use research projects. An older service does not say so and refuses.
    public let phone: Bool?
    /// Whether it also takes the text of a material from a phone, as a project of the phone brings it.
    public let upload: Bool?
}

public struct PairingReceipt: Codable, Sendable, Equatable {
    public let id: String
    public let pairing: String
    public let expires: Int
}

public struct PairedDevice: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let label: String
    public let expires: Int
}

public struct PairedDeviceList: Codable, Sendable, Equatable {
    public let items: [PairedDevice]
}

public struct RedeemedDevice: Codable, Sendable, Equatable {
    public let id: String
    public let token: String
    public let expires: Int
}

public struct UnpairReceipt: Codable, Sendable, Equatable {
    public let revoked: Bool
}

public struct ShelfItem: Codable, Sendable, Equatable, Identifiable {
    public let kind: ResourceKind
    public let id: String
    public var title: String
    public var rev: Int
    public var updated: Int
    // Services without `capabilities.library` leave out the rest.
    public let owner: String?
    public var shared: Bool?
    public let category: String?
    public let source: String?
    public let summary: String?
    public var read: Bool?
    public var starred: Bool?
    public var later: Bool?
    public var notes: Int?
    /// Set by a service on a summary that it wrote about a programme, a meeting or a theme. Such a page is no episode.
    public private(set) var overview: Bool?
    /// The number of the reader's own personal state, and 0 when there is none. Older services leave it out.
    public private(set) var personal: Int?
    // Only the library of a phone names these.
    public private(set) var author: String?
    public private(set) var published: Int?
    public private(set) var link: String?
    /// The revision that last changed the text itself. Sharing an article moves only `rev`.
    public private(set) var textRev: Int?
    /// About how many bytes this phone would keep of it, without any audio. Older services leave it out.
    public private(set) var size: Int?
    /// Duration of a podcast episode, when known. Older services omit it.
    public private(set) var seconds: Int?
    /// Of a talk at a meeting: its track, and its place in the agenda. Older services leave them out.
    public private(set) var track: String?
    public private(set) var number: Int?

    /// What the connected service has of an article that stands in the lists of a phone.
    public enum Away: String, Codable, Sendable {
        /// The person's own, and its text is not on this phone.
        case own
        /// A report, which never comes to the phone.
        case report
        /// Of another person.
        case shared
        /// The phone has this article with another text, and the one of the service is later.
        case version
    }
    /// Only the library of a phone says this. Whatever a service sends here is dropped.
    public var away: Away?

    public init(kind: ResourceKind, id: String, title: String, rev: Int, updated: Int, owner: String? = nil, shared: Bool? = nil,
                category: String? = nil, source: String? = nil, summary: String? = nil, read: Bool? = nil,
                starred: Bool? = nil, later: Bool? = nil, notes: Int? = nil) {
        (self.kind, self.id, self.title, self.rev, self.updated) = (kind, id, title, rev, updated)
        (self.owner, self.shared, self.category, self.source, self.summary) = (owner, shared, category, source, summary)
        (self.read, self.starred, self.later, self.notes) = (read, starred, later, notes)
    }

    public var sourceRevision: SourceRevision { SourceRevision(rawValue: rev) }
}

public struct ShelfPage: Codable, Sendable, Equatable {
    public let items: [ShelfItem]
    public let next: String?
    // Only the library of a phone says these about a search.
    public private(set) var hits: [ShelfHit]?
    /// There are more results than are shown.
    public private(set) var isCut: Bool?

    /// As a service may say it, which knows nothing of the phone.
    func fromService() -> ShelfPage {
        guard items.contains(where: { $0.away != nil }) else { return self }
        var page = ShelfPage(items: items.map { var item = $0; item.away = nil; return item }, next: next)
        (page.hits, page.isCut) = (hits, isCut)
        return page
    }
}

/// Where the words of a search stand in one result.
public struct ShelfHit: Codable, Sendable, Equatable {
    public enum Place: String, Codable, Sendable { case body, note, quote, reflection, transcript, tag }

    /// The article.
    public let id: String
    public let place: Place
    public let excerpt: String
    /// The highlight whose words or note were found.
    public let mark: UUID?
    /// The part of the transcript.
    public let part: Int?

    public init(id: String, place: Place, excerpt: String, mark: UUID? = nil, part: Int? = nil) {
        (self.id, self.place, self.excerpt, self.mark, self.part) = (id, place, excerpt, mark, part)
    }
}

public enum ReadingSection: String, Codable, Sendable, Hashable {
    case body
    case summary
}

public struct ReadingMark: Codable, Sendable, Equatable {
    public let section: ReadingSection
    public let paragraph: Int
    public let note: String

    public init(section: ReadingSection, paragraph: Int, note: String) {
        self.section = section
        self.paragraph = paragraph
        self.note = note
    }
}

public struct ReaderDocument: Codable, Sendable, Equatable, Identifiable {
    public let kind: ResourceKind
    public let id: String
    public let title: String
    public let rev: Int
    public let updated: Int
    public let body: String
    public let summary: String
    public let section: ReadingSection
    public let paragraph: Int
    public let marks: [ReadingMark]
    public let version: Int
    public let owner: String?
    public let shared: Bool?
    public let video: String?
    /// The page of an episode that is no video.
    public private(set) var page: String?
    // Only the library of a phone names these.
    public private(set) var author: String?
    public private(set) var published: Int?
    public private(set) var seconds: Int?
    /// The PDF that a paper was taken from.
    public private(set) var paper: String?

    public var sourceRevision: SourceRevision { SourceRevision(rawValue: rev) }
    public var readingVersion: ReadingStateVersion { ReadingStateVersion(rawValue: version) }

    /// The same text after this device saved its reading state.
    public func saved(version: Int, section: ReadingSection, paragraph: Int, marks: [ReadingMark]) -> ReaderDocument {
        ReaderDocument(kind: kind, id: id, title: title, rev: rev, updated: updated, body: body, summary: summary, section: section,
                       paragraph: paragraph, marks: marks, version: version, owner: owner, shared: shared, video: video, page: page, author: author, published: published,
                       seconds: seconds, paper: paper)
    }
}

public struct ReadingSaveReceipt: Codable, Sendable, Equatable {
    public let version: Int

    public var readingVersion: ReadingStateVersion { ReadingStateVersion(rawValue: version) }
}

public enum ContinuityType: String, Codable, Sendable, Hashable {
    case reading
    case task
    case review
}

public struct ContinuityTarget: Codable, Sendable, Equatable, Hashable {
    public let kind: String
    public let id: String?

    public init(kind: String, id: String? = nil) {
        self.kind = kind
        self.id = id
    }

    public static func session(id: String) -> ContinuityTarget {
        ContinuityTarget(kind: "session", id: id)
    }

    public static func preferences() -> ContinuityTarget {
        ContinuityTarget(kind: "preferences", id: nil)
    }

    public static func resource(kind: ResourceKind, id: String) -> ContinuityTarget {
        ContinuityTarget(kind: kind.rawValue, id: id)
    }
}

public struct ContinuityActivity: Codable, Sendable, Equatable, Identifiable {
    public let activityID: String
    public let type: ContinuityType
    public let target: ContinuityTarget
    public let title: String
    public let stateVersion: Int
    public let sourceRev: Int?
    public let confirmedAt: Int
    public let deviceLabel: String?

    public var id: String { activityID }
}

public struct ContinuityPage: Codable, Sendable, Equatable {
    public let items: [ContinuityActivity]
    public let next: String?
}

public struct PersonalPosition: Codable, Sendable, Equatable {
    public let rev: Int?
    public let section: ReadingSection?
    public let paragraph: Int?
    public let page: Int?
    public let ms: Int?

    public init(rev: Int? = nil, section: ReadingSection? = nil, paragraph: Int? = nil, page: Int? = nil, ms: Int? = nil) {
        self.rev = rev
        self.section = section
        self.paragraph = paragraph
        self.page = page
        self.ms = ms
    }
}

public struct PersonalAppearance: Codable, Sendable, Equatable {
    public let theme: String?
    public let language: String?
    public let titleFont: String?
    public let bodyFont: String?

    public init(theme: String? = nil, language: String? = nil, titleFont: String? = nil, bodyFont: String? = nil) {
        self.theme = theme
        self.language = language
        self.titleFont = titleFont
        self.bodyFont = bodyFont
    }
}

/// A mark on exact words. Positions count the Unicode scalars of the Markdown paragraph, not of what a screen shows.
public struct ExactMark: Codable, Sendable, Equatable {
    public enum State: String, Codable, Sendable { case current, moved, changed }

    public let section: ReadingSection
    public let state: State
    public let paragraph, start, end: Int?
    /// Missing when another member took the words out of the article.
    public let quote: String?
    public let note: String
    public let updatedAt: Int?

    public var range: Range<Int>? {
        guard state != .changed, let start, let end, start >= 0, start < end else { return nil }
        return start..<end
    }
}

/// Notes on former texts that were neither put back nor discarded.
public struct EarlierNotes: Codable, Sendable, Equatable {
    public struct Item: Codable, Sendable, Equatable, Identifiable {
        public let id: String
        public let section: ReadingSection
        public let paragraph: Int
        public let note: String
        public let quote: String?
        /// Paragraphs of the present text that are the same.
        public let places: [Int]
    }

    public let rev, version: Int
    public let more: Bool
    public let items: [Item]

    public init(rev: Int, version: Int, more: Bool, items: [Item]) {
        (self.rev, self.version, self.more, self.items) = (rev, version, more, items)
    }
}

public struct ReportCapabilities: Codable, Sendable, Equatable {
    public let version: Int
    public let save: Bool

    private enum CodingKeys: String, CodingKey { case version, save }

    public init(from decoder: Decoder) throws {
        let fields = try? decoder.container(keyedBy: CodingKeys.self)
        version = (try? fields?.decode(Int.self, forKey: .version)) ?? 0
        save = version == 1 && (try? fields?.decode(Bool.self, forKey: .save)) == true
    }

    public var isSupported: Bool { version == 1 }
}

/// The sources of a report as this reader may see them now.
public struct ReportOrigin: Codable, Sendable, Equatable {
    public struct Source: Codable, Sendable, Equatable {
        public enum State: String, Codable, Sendable { case current, moved, changed, unavailable }

        public let state: State
        public let kind: ResourceKind?
        public let id, title: String?
        public let rev: Int?
        public let section: ReadingSection?
        public let paragraph: Int?
        public let quote: String?

        /// Leads back to the passage. Nil when it was edited or is out of reach.
        public var passage: ReviewSource? {
            guard state == .current || state == .moved, let kind, let id, let rev, let section, let paragraph, let quote else { return nil }
            return ReviewSource(kind: kind, id: id, rev: rev, section: section, paragraph: paragraph, quote: quote)
        }
    }

    public let id: String
    public let rev: Int
    public let sources: [Source]
    let next: Int?
    /// The edition before this one. Only its owner learns of it.
    public let previous: String?

    func followed(by more: ReportOrigin) -> ReportOrigin {
        ReportOrigin(id: id, rev: rev, sources: sources + more.sources, next: more.next, previous: previous)
    }
}

public struct PersonalFields: Codable, Sendable, Equatable {
    public let read: Bool?
    public let starred: Bool?
    public let later: Bool?
    public let tags: [String]?
    public let remark: String?
    public let positions: [String: PersonalPosition]?
    public let appearance: PersonalAppearance?
    public let marksByID: [String: ExactMark]?

    public init(
        read: Bool? = nil,
        starred: Bool? = nil,
        later: Bool? = nil,
        tags: [String]? = nil,
        remark: String? = nil,
        positions: [String: PersonalPosition]? = nil,
        appearance: PersonalAppearance? = nil,
        marksByID: [String: ExactMark]? = nil
    ) {
        self.read = read
        self.starred = starred
        self.later = later
        self.tags = tags
        self.remark = remark
        self.positions = positions
        self.appearance = appearance
        self.marksByID = marksByID
    }
}

public struct PersonalState: Codable, Sendable, Equatable {
    public let version: Int
    public let sourceRev: Int?
    public let fields: PersonalFields
    /// The revision of the text that the places of the marks belong to. Older services leave it out.
    public let rev: Int?
    /// Another value after every restore of the service from a backup.
    public let restored: String?

    public var personalVersion: PersonalStateVersion { PersonalStateVersion(rawValue: version) }
    public var sourceRevision: SourceRevision? { sourceRev.map(SourceRevision.init(rawValue:)) }
}

public struct PersonalPatchReceipt: Codable, Sendable, Equatable {
    public let version: Int
    public let confirmedAt: Int

    public var personalVersion: PersonalStateVersion { PersonalStateVersion(rawValue: version) }
}

public struct HandoffReceipt: Codable, Sendable, Equatable {
    public let workspace: String
    public let ref: String
    public let expires: Int
}

public struct HandoffResolution: Codable, Sendable, Equatable {
    public let type: ContinuityType
    public let target: ContinuityTarget
    public let stateVersion: Int
    public let sourceRev: Int?
    public let expires: Int
}

public struct ServiceFailure: Error, LocalizedError, Equatable, Sendable {
    public let statusCode: Int
    public let serverError: String?

    public init(statusCode: Int, serverError: String? = nil) {
        self.statusCode = statusCode
        self.serverError = serverError
    }

    public var errorDescription: String? {
        switch statusCode {
        case 401, 403: "凭据已失效或权限不足，请重新连接。"
        case 404: "内容已移除或不再共享。"
        case 409: "版本已变化或请求冲突，请保留草稿并重新读取。"
        case 413 where serverError == "storage_limit": "你的存储空间已满，这次没有保存。请联系管理员提高上限。"
        case 413: "资料超过服务允许的大小。"
        case 429: "已达到本账号的任务限额。"
        case 503: "此服务暂不可用。"
        default: serverError ?? "无法完成请求，请检查地址、协议版本和服务状态。"
        }
    }
}

/// Offline persistence is strictly scoped by document ownership.
public enum OfflineCachePolicy {
    public static func permitsPersistentCache(owner: String?, member: String, role: ServiceRole) -> Bool {
        guard role != .guest, !member.isEmpty, let owner, !owner.isEmpty else {
            return false
        }
        return owner == member
    }
}

public enum SharedEditAction: Equatable, Sendable {
    case readOnly
    case directSave
    case warnUnshare
    case warnUnshareRequiresPrimaryReshare
}

/// Editing or renaming a document via `put` revokes existing shares on the server.
public enum SharedEditPolicy {
    public static func plan(
        owner: String?,
        member: String,
        shared: Bool?,
        paired: Bool,
        service: ServiceMode
    ) -> SharedEditAction {
        guard !member.isEmpty, let owner, owner == member else {
            return .readOnly
        }
        // Conservative on Team when the server did not report `shared` explicitly.
        let mayBeShared = (shared == true) || (service == .team && shared == nil)
        guard mayBeShared else {
            return .directSave
        }
        return paired ? .warnUnshareRequiresPrimaryReshare : .warnUnshare
    }
}
