import Foundation

struct PublicationRecord: Decodable, Identifiable, Sendable, Equatable {
    let id, kind, title, text, nickname: String
    let created, withdrawn, seq: Int
    let legacyKind: String?

    var isLegacy: Bool { seq < 0 }

    init(id: String, kind: String, title: String, text: String, nickname: String,
         created: Int, withdrawn: Int, seq: Int, legacyKind: String? = nil) {
        self.id = id
        self.kind = kind
        self.title = title
        self.text = text
        self.nickname = nickname
        self.created = created
        self.withdrawn = withdrawn
        self.seq = seq
        self.legacyKind = legacyKind
    }
}

struct PublicationPage: Decodable, Sendable {
    let items: [PublicationRecord]
    let next: Int?

    func isValid(before: Int?, allowsHistory: Bool) -> Bool {
        guard before != 0, allowsHistory || (before ?? 1) > 0 else { return false }
        var limit = before
        var ids = Set<String>()
        for item in items {
            guard ["annotation", "clip"].contains(item.kind), !item.id.isEmpty,
                  ids.insert(item.id).inserted, item.seq != 0,
                  limit.map({ item.seq < $0 }) ?? true,
                  item.created > 0, item.withdrawn >= 0,
                  allowsHistory || (!item.isLegacy && item.withdrawn == 0) else { return false }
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

    func publicationList(before: Int? = nil) async throws -> PublicationPage {
        try await publicationPage("publication_list", before: before, allowsHistory: false)
    }

    private func publicationPage(_ operation: String, before: Int?, allowsHistory: Bool) async throws -> PublicationPage {
        let page: PublicationPage = try await call(operation, before.map { ["before": $0] } ?? [:])
        guard page.isValid(before: before, allowsHistory: allowsHistory) else { throw Failure(code: 400) }
        return page
    }

    func withdrawPublication(id: String) async throws {
        struct Receipt: Decodable { let id: String; let withdrawn: Int }
        let response: Receipt = try await call("publication_withdraw", ["id":id, "confirm":true])
        guard response.id == id, response.withdrawn > 0 else { throw Failure(code: 400) }
    }

    func publish(request: String, kind: String, title: String, text: String, nickname: String) async throws {
        struct Receipt: Decodable { let id: String; let withdrawn: Int }
        let receipt: Receipt = try await call("publication_publish", ["request":request, "kind":kind,
            "title":title, "text":text, "nickname":nickname, "confirm":true])
        guard !receipt.id.isEmpty, receipt.withdrawn == 0 else { throw Failure(code:400) }
    }
}
