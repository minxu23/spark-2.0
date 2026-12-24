import Foundation

struct PublicationRecord: Decodable, Identifiable, Sendable, Equatable {
    let id, kind, title, text, nickname: String
    let created, withdrawn, seq: Int
    let legacyKind: String?
    let url: String?
    let hidden: Bool
    let pictures: Int
    /// The member who posted it. The service tells only the owner.
    let author: String?

    var isLegacy: Bool { seq < 0 }
    var link: URL? { url.flatMap(PublicLink.init)?.url }

    init(id: String, kind: String, title: String, text: String, nickname: String,
         created: Int, withdrawn: Int, seq: Int, legacyKind: String? = nil,
         url: String? = nil, hidden: Bool = false, pictures: Int = 0,
         author: String? = nil) {
        self.id = id
        self.kind = kind
        self.title = title
        self.text = text
        self.nickname = nickname
        self.created = created
        self.withdrawn = withdrawn
        self.seq = seq
        self.legacyKind = legacyKind
        self.url = url
        self.hidden = hidden
        self.pictures = pictures
        self.author = author
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, title, text, nickname, created, withdrawn, seq, legacyKind, url, hidden, pictures, author
    }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        kind = try values.decode(String.self, forKey: .kind)
        title = try values.decode(String.self, forKey: .title)
        text = try values.decode(String.self, forKey: .text)
        nickname = try values.decode(String.self, forKey: .nickname)
        created = try values.decode(Int.self, forKey: .created)
        withdrawn = try values.decode(Int.self, forKey: .withdrawn)
        seq = try values.decode(Int.self, forKey: .seq)
        legacyKind = try values.decodeIfPresent(String.self, forKey: .legacyKind)
        url = try values.decodeIfPresent(String.self, forKey: .url)
        pictures = try values.decodeIfPresent(Int.self, forKey: .pictures) ?? 0
        author = try values.decodeIfPresent(String.self, forKey: .author)
        // The service returns its stored 0 or 1 here, and omits the field when the record is visible.
        if let flag = try? values.decodeIfPresent(Bool.self, forKey: .hidden) {
            hidden = flag
        } else {
            hidden = try (values.decodeIfPresent(Int.self, forKey: .hidden) ?? 0) != 0
        }
    }
}

/// A public address the service accepts: HTTPS, without credentials, fragment or white space.
struct PublicLink: Equatable {
    let url: URL

    init?(_ text: String) {
        guard text.unicodeScalars.count <= 2048, text.hasPrefix("https://"),
              !text.contains(where: { $0.isWhitespace || #"#\<>"^`{|}"#.contains($0) }),
              let parts = URLComponents(string: text), parts.host?.isEmpty == false,
              parts.user == nil, parts.password == nil, let url = parts.url else { return nil }
        self.url = url
    }
}

/// The public copy of one of the member's own documents. Preparing it publishes nothing.
struct PublicationCopy: Decodable, Sendable, Equatable {
    let title, text, url: String
    let rev, notes, images: Int
    let localPaths: Bool
    /// Attachments that may be published with the text. Missing on services without this feature.
    var pictures: [Attachment]? = nil
    /// HEIC attachments left out of `pictures`. Missing on older services.
    var heic: Int? = nil

    struct Attachment: Decodable, Sendable, Equatable { let name, type: String }
}

struct PublicationSource: Sendable, Equatable {
    let id: String
    let rev: Int
}

/// One body paragraph of the member's own copy. The service matches it with the same paragraph elsewhere.
struct PublicationAnchor: Sendable, Equatable {
    let kind, id: String
    let rev, paragraph: Int
}

struct PublicationPage: Decodable, Sendable {
    let items: [PublicationRecord]
    let next: Int?

    func isValid(before: Int?, allowsHistory: Bool, hidden: Bool = false) -> Bool {
        guard before != 0, allowsHistory || (before ?? 1) > 0 else { return false }
        var limit = before
        var ids = Set<String>()
        for item in items {
            guard ["annotation", "clip"].contains(item.kind), !item.id.isEmpty,
                  ids.insert(item.id).inserted, item.seq != 0,
                  limit.map({ item.seq < $0 }) ?? true,
                  item.created > 0, item.withdrawn >= 0,
                  allowsHistory || (!item.isLegacy && item.withdrawn == 0 && item.hidden == hidden) else { return false }
            if let legacyKind = item.legacyKind {
                guard item.isLegacy, ["note", "reflection", "recommendation"].contains(legacyKind)
                else { return false }
            }
            limit = item.seq
        }
        return next == nil || next == items.last?.seq
    }
}

extension ServiceConnection {
    func publicationHistory(before: Int? = nil) async throws -> PublicationPage {
        try await publicationPage("publication_history", before: before, allowsHistory: true)
    }

    /// Only the owner may list posts that were taken down.
    func publicationList(before: Int? = nil, hidden: Bool = false) async throws -> PublicationPage {
        try await publicationPage("publication_list", before: before, allowsHistory: false, hidden: hidden)
    }

    private func publicationPage(_ operation: String, before: Int?, allowsHistory: Bool,
                                 hidden: Bool = false) async throws -> PublicationPage {
        var payload: [String: Any] = [:]
        if let before { payload["before"] = before }
        if hidden { payload["hidden"] = true }
        let page: PublicationPage = try await call(operation, payload)
        guard page.isValid(before: before, allowsHistory: allowsHistory, hidden: hidden) else { throw Failure(code: 400) }
        return page
    }

    func withdrawPublication(id: String) async throws {
        struct Receipt: Decodable { let id: String; let withdrawn: Int }
        let response: Receipt = try await call("publication_withdraw", ["id":id, "confirm":true])
        guard response.id == id, response.withdrawn > 0 else { throw Failure(code: 400) }
    }

    func hidePublication(id: String, hidden: Bool) async throws {
        struct Receipt: Decodable { let id: String; let hidden: Bool }
        let response: Receipt = try await call("publication_hide", ["id": id, "hidden": hidden, "confirm": true])
        guard response.id == id, response.hidden == hidden else { throw Failure(code: 0) }
    }

    func preparePublication(id: String, placed: Bool = false) async throws -> PublicationCopy {
        let copy: PublicationCopy = try await call("publication_prepare", placed ? ["id": id, "placed": true] : ["id": id])
        guard copy.rev > 0, copy.notes >= 0, copy.images >= 0 else { throw Failure(code: 0) }
        return copy
    }

    /// Optional fields are sent only when set, because older services reject unknown fields.
    func publish(request: String, kind: String, title: String, text: String, nickname: String,
                 url: String = "", source: PublicationSource? = nil,
                 pictures: [String] = [], anchor: PublicationAnchor? = nil) async throws {
        struct Receipt: Decodable { let id: String; let withdrawn: Int }
        var payload: [String: Any] = ["request":request, "kind":kind,
            "title":title, "text":text, "nickname":nickname, "confirm":true]
        if !url.isEmpty { payload["url"] = url }
        if let source { payload["source"] = ["id": source.id, "rev": source.rev] as [String: Any] }
        if !pictures.isEmpty { payload["pictures"] = pictures }
        if let anchor {
            payload["anchor"] = ["kind": anchor.kind, "id": anchor.id, "rev": anchor.rev,
                                 "paragraph": anchor.paragraph] as [String: Any]
        }
        let receipt: Receipt = try await call("publication_publish", payload)
        // The service did store the post, so an unexpected receipt is an unknown result, not a rejection.
        guard !receipt.id.isEmpty, receipt.withdrawn == 0 else { throw Failure(code:0) }
    }
}
