import Foundation
import SparkCore

/// Personal reading material, separate from signed evidence and model selections.
public enum StudyCitationTarget: Identifiable, Sendable {
    case report(ResearchArchive)
    case draft(Episodes.StudyFrame)

    public var id: String {
        switch self {
        case .report(let report): "report-" + report.id.uuidString
        case .draft(let frame): "draft-" + frame.id.uuidString
        }
    }
}

/// A reference carries no reusable words, title, credentials or permission grant.
public struct StudyCitation: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    let source: String
    public let revision: Int
    public let section: ReadingSection
    public let paragraph: Int
    public let block: Int
    public let summary: Bool
    let digest: String

    fileprivate init(scope: String, source: String, revision: Int, section: ReadingSection, paragraph: Int, block: Int,
                     summary: Bool, digest: String, title: String, raw: String) {
        self.source = source
        self.revision = revision
        self.section = section
        self.paragraph = paragraph
        self.block = block
        self.summary = summary
        self.digest = digest
        id = ResearchArchive.fingerprint("reading-citation-v1", [
            scope, source, String(revision), section.rawValue, String(paragraph), String(block),
            String(summary), digest, title, raw
        ])
    }
}

extension LocalLibrary {
    /// Local reader serves one body, with an optional embedded summary.
    /// Never follow a matching sentence into a different paragraph or revision.
    @discardableResult fileprivate func checkCitation(_ ref: StudyCitation, scope: String) throws -> String {
        try Task.checkCancellation()
        guard Self.isName(ref.source), ref.section == .body,
              let item = try entry(ref.source), item.rev == ref.revision, !item.archived,
              item.page == nil, item.origin == nil, item.sources == nil,
              !["报告", "简报", "随手记", "笔记", "保险箱"].contains(item.category)
        else { throw Problem.missing }
        let body = try text(item)
        let digest = SparkTransport.fingerprint(Data(("\u{0}" + body).utf8))
        guard digest == ref.digest else { throw Problem.missing }
        let parts = SparkText.paragraphs(body)
        guard parts.indices.contains(ref.paragraph) else { throw Problem.missing }
        let raw = parts[ref.paragraph]
        guard raw != Self.placeholder, raw != Self.unread,
              ref == StudyCitation(scope: scope, source: item.id, revision: item.rev, section: .body, paragraph: ref.paragraph,
                                   block: ref.block, summary: ref.summary, digest: digest, title: item.title, raw: raw)
        else { throw Problem.missing }
        return item.title
    }

    private struct Materials: Codable {
        let key: String
        var references: [StudyCitation]
    }

    /// Revalidate both ends in one library actor turn. Never rewrite the archive or draft.
    fileprivate func citations(for target: StudyCitationTarget, scope: String,
                               adding ref: StudyCitation? = nil) throws -> [StudyCitation] {
        try Task.checkCancellation()
        let directory = root.appending(path: "Brain/Citations")
        let name = ResearchArchive.fingerprint("citation-file", [scope, target.id])
        let url = directory.appending(path: name + ".json")
        // Most topics have no reading references. Do not decode every signed archive on the home page.
        let data: Data?
        do { data = try Data(contentsOf: url) }
        catch CocoaError.fileReadNoSuchFile {
            guard ref != nil else { return [] }
            data = nil
        }
        let signature: String
        switch target {
        case .report(let report):
            signature = try checkedStudySignature(report)
        case .draft(let draft):
            let file = root.appending(path: "Brain/Frames/\(draft.id.uuidString).json")
            let data = try Data(contentsOf: file)
            let stored = try JSONDecoder().decode(Episodes.StudyFrame.self, from: data)
            guard stored.id == draft.id, stored.created == draft.created, stored.dialogue == draft.dialogue
            else { throw Problem.missing }
            signature = SparkTransport.fingerprint(data)
        }
        let key = ResearchArchive.fingerprint("study-citations-v1", [scope, target.id, signature])
        var records = try data.map { try JSONDecoder().decode(Materials.self, from: $0) }
            ?? Materials(key: key, references: [])
        guard records.key == key, Set(records.references.map(\.id)).count == records.references.count,
              records.references.allSatisfy({ Self.isName($0.source) && (0..<Int.max).contains($0.paragraph) })
        else { throw Problem.disk }
        if let ref {
            try checkCitation(ref, scope: scope)
            if !records.references.contains(ref) {
                guard !records.references.contains(where: { $0.id == ref.id }) else { throw Problem.disk }
                records.references.insert(ref, at: 0)
                try Task.checkCancellation()
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                try JSONEncoder().encode(records).write(to: url, options: Self.options)
            }
        }
        return records.references
    }

    fileprivate func reviewedCitations(for target: StudyCitationTarget, scope: String) throws -> [StudyCitationRow] {
        try citations(for: target, scope: scope).map { ref in
            try Task.checkCancellation()
            return StudyCitationRow(reference: ref, title: try? checkCitation(ref, scope: scope))
        }
    }

    fileprivate func verify(_ ref: StudyCitation, in target: StudyCitationTarget, scope: String) throws {
        guard try citations(for: target, scope: scope).contains(ref) else { throw Problem.missing }
        try checkCitation(ref, scope: scope)
    }
}

/// A failed source check never supplies a title or text to the review sheet.
public struct StudyCitationRow: Identifiable, Sendable {
    public var id: String { reference.id }
    public let reference: StudyCitation
    public let title: String?
}

extension Episodes {
    public struct CitationAccess: Hashable, Sendable {
        fileprivate let local: SessionGeneration
        fileprivate let service: SessionGeneration?
        let scope: String
        fileprivate let revision: Int
        fileprivate let sync: Date?
    }

    public var citationAccess: CitationAccess? {
        guard let session, session.episodes === self, let local = session.current, local.isLocal,
              !local.ended, !session.restoring, session.restoreProblem == nil else { return nil }
        let service = session.connection
        guard !session.isExpired else { return nil }
        var identity = [local.identity.file]
        if let service {
            guard !service.ended, !service.unconfirmed, service.info.paired, service.info.isActive,
                  !service.info.member.isEmpty, !service.info.workspace.isEmpty,
                  service.expires > Int(Date.now.timeIntervalSince1970) else { return nil }
            identity += [service.identity.service, service.info.workspace, service.info.member, service.route.place]
        }
        let scope = ResearchArchive.fingerprint("local-study", identity)
        return CitationAccess(local: local.id, service: service?.id, scope: scope,
                              revision: local.revision, sync: session.librarySync?.last)
    }

    func requireAccess(_ access: CitationAccess) throws {
        try Task.checkCancellation()
        guard citationAccess == access else { throw LocalLibrary.Problem.missing }
    }

    private func anchor(_ page: ReaderPage, revision: Int, section: ReadingSection, paragraph: Int,
                        block: Int) throws -> StudyCitation {
        guard let access = citationAccess, page.episodes === self, page.connection === session?.current, !page.isOver,
              page.problem == nil, page.offlineSince == nil, page.item.away == nil,
              let document = page.document, document.owner == LocalLibrary.member, document.shared == false,
              document.id == page.item.id, document.rev == revision,
              page.blocks[section]?.contains(where: { $0.id == block && $0.paragraph == paragraph }) == true,
              let parts = page.paragraphs[section], parts.indices.contains(paragraph),
              let quote = page.words(of: paragraph, in: section),
              !quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw LocalLibrary.Problem.missing }
        return StudyCitation(scope: access.scope, source: document.id, revision: revision, section: section, paragraph: paragraph,
                             block: block, summary: page.isSummary(block, in: section), digest: page.digest,
                             title: document.title, raw: parts[paragraph])
    }

    public func citation(on page: ReaderPage, revision: Int, section: ReadingSection, paragraph: Int,
                         block: Int, access: CitationAccess) async throws -> StudyCitation {
        try requireAccess(access)
        let ref = try anchor(page, revision: revision, section: section, paragraph: paragraph, block: block)
        try await library.checkCitation(ref, scope: access.scope)
        try requireAccess(access)
        guard matchesCitation(ref, on: page) else { throw LocalLibrary.Problem.missing }
        return ref
    }

    public func matchesCitation(_ ref: StudyCitation, on page: ReaderPage) -> Bool {
        (try? anchor(page, revision: ref.revision, section: ref.section, paragraph: ref.paragraph, block: ref.block)) == ref
    }

    public func addCitation(_ ref: StudyCitation, from page: ReaderPage, to target: StudyCitationTarget,
                            access: CitationAccess) async throws {
        try requireAccess(access)
        guard matchesCitation(ref, on: page) else { throw LocalLibrary.Problem.missing }
        _ = try await library.citations(for: target, scope: access.scope, adding: ref)
        try requireAccess(access)
    }

    public func citations(for target: StudyCitationTarget, access: CitationAccess) async throws -> [StudyCitation] {
        try requireAccess(access)
        let refs = try await library.citations(for: target, scope: access.scope)
        try requireAccess(access)
        return refs
    }

    public func reviewCitations(for target: StudyCitationTarget, access: CitationAccess) async throws -> [StudyCitationRow] {
        try requireAccess(access)
        let rows = try await library.reviewedCitations(for: target, scope: access.scope)
        try requireAccess(access)
        return rows
    }

    public func openCitation(_ ref: StudyCitation, in target: StudyCitationTarget,
                             access: CitationAccess) async throws -> ReaderPage {
        try requireAccess(access)
        try await library.verify(ref, in: target, scope: access.scope)
        try requireAccess(access)
        guard let local = session?.current else { throw LocalLibrary.Problem.missing }
        let page = local.page(kind: .doc, id: ref.source, title: "", updated: 0)
        guard page.connection === local else { throw LocalLibrary.Problem.missing }
        await page.read()
        try requireAccess(access)
        try await library.verify(ref, in: target, scope: access.scope)
        try requireAccess(access)
        guard matchesCitation(ref, on: page) else { throw LocalLibrary.Problem.missing }
        page.go(to: ref.section, block: ref.block)
        return page
    }
}
