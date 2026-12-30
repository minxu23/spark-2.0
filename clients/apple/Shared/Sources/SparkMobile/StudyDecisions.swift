import Foundation
import SparkCore

/// Personal decisions are local annotations, separate from signed report drafts.
/// Only revisions advance the claim number. A restore appends a revision too.
public struct StudyDecision: Codable, Identifiable, Sendable, Equatable {
    public enum Action: String, Codable, Sendable {
        case revise, keep, tomorrow, week, evidence, valid, uncertain, rejected
    }
    public let id: UUID
    public let date: Date
    public let claim: String
    public let action: Action
    public let text: String
    public let reason: String
    public let due: Date?
    /// Evidence numbers in this archive at revision time. Older entries have no snapshot.
    public internal(set) var citations: [Int]? = nil

    /// Only the original version inherits the report's evidence. A legacy revision
    /// without a snapshot stays unknown, even if an earlier snapshot exists.
    public static func currentCitations(for claim: String, original: [Int], decisions: [StudyDecision]) -> [Int]? {
        guard let revision = decisions.last(where: { $0.claim == claim && $0.action == .revise }) else {
            return original
        }
        return revision.citations
    }

    /// Keep the report's order and allow an explicit opt-in for previously dropped evidence.
    public static func revisionCitations(original: [Int], current: [Int]?, toggled: Set<Int>) -> [Int] {
        let selected = Set(current ?? []).symmetricDifference(toggled)
        return original.filter { selected.contains($0) }
    }
}

public extension Episodes {
    func studyDecisions(_ archive: ResearchArchive) async throws -> [StudyDecision] {
        guard let access = citationAccess else { throw LocalLibrary.Problem.missing }
        try requireAccess(access)
        let entries = try await library.studyDecisions(archive, scope: access.scope)
        try requireAccess(access)
        return entries
    }

    func recordDecision(_ archive: ResearchArchive, claim: String, action: StudyDecision.Action,
                        text: String, reason: String, after last: UUID?, citations: [Int]? = nil,
                        access expected: CitationAccess? = nil) async throws -> [StudyDecision] {
        guard let access = expected ?? citationAccess else { throw LocalLibrary.Problem.missing }
        try requireAccess(access)
        let entries = try await library.recordDecision(archive, scope: access.scope, claim: claim, action: action,
                                                       text: text, reason: reason, after: last, citations: citations)
        try requireAccess(access)
        return entries
    }
}

extension LocalLibrary {
    private struct Decisions: Codable {
        let scope: String
        let archive: UUID
        let signature: String
        var entries: [StudyDecision]
    }

    /// Unscoped UUID.json files have no reliable owner. Never adopt, overwrite or delete them.
    private func decisionFile(_ id: UUID, scope: String) -> URL {
        let name = ResearchArchive.fingerprint("study-decisions-v1", [scope, id.uuidString])
        return root.appending(path: "Brain/Decisions").appending(path: name + ".json")
    }

    /// Also used by reading citations, without reading anyone's judgment history.
    func checkedStudySignature(_ archive: ResearchArchive) throws -> String {
        try Task.checkCancellation()
        let original = root.appending(path: "Brain/Archives").appending(path: archive.id.uuidString + ".json")
        let stored = try JSONDecoder().decode(ResearchArchive.self, from: Data(contentsOf: original))
        guard stored.id == archive.id, stored.markdown == archive.markdown, stored.question == archive.question,
              let inputs = stored.inputs, inputs == archive.inputs, !inputs.ids.isEmpty,
              let excerpts = stored.excerpts, excerpts.count == inputs.ids.count,
              let sources = stored.evidence?.sources, sources.count == excerpts.count,
              let shown = archive.excerpts, shown.count == excerpts.count, archive.evidence?.sources == sources,
              stored.claims.map(\.text) == archive.claims.map(\.text),
              stored.claims.map(\.id) == archive.claims.map(\.id),
              stored.claims.map(\.citations) == archive.claims.map(\.citations) else { throw Problem.missing }
        for (n, id) in inputs.ids.enumerated() {
            let source = excerpts[n]
            guard Self.isName(id), let item = try entry(id), !item.archived, item.page == nil, item.origin == nil,
                  !["报告","简报","随手记","笔记","保险箱"].contains(item.category),
                  item.title == source.title, item.rev == source.revision,
                  shown[n].title == item.title, shown[n].revision == item.rev, shown[n].paragraphs == source.paragraphs,
                  sources[n] == ResearchEvidence.Source(id: id, carrier: nil, paragraphs: source.paragraphs)
            else { throw Problem.missing }
        }
        return ResearchArchive.fingerprint(archive.id.uuidString,
            [archive.question, archive.markdown] + inputs.ids + sources.map(\.revision) + stored.claims.map(\.text))
    }

    private func checkedDecisions(_ archive: ResearchArchive, scope: String) throws -> Decisions {
        let signature = try checkedStudySignature(archive)
        let file = decisionFile(archive.id, scope: scope)
        let data: Data
        do { data = try Data(contentsOf: file) }
        catch CocoaError.fileReadNoSuchFile { return Decisions(scope: scope, archive: archive.id, signature: signature, entries: []) }
        let result = try JSONDecoder().decode(Decisions.self, from: data)
        guard result.scope == scope, result.archive == archive.id, result.signature == signature else { throw Problem.disk }
        for entry in result.entries {
            guard let ids = entry.citations else { continue }
            guard let claim = archive.claims.first(where: { $0.id == entry.claim }),
                  entry.action == .revise, !ids.isEmpty, Set(ids).count == ids.count,
                  Set(ids).isSubset(of: claim.citations) else { throw Problem.disk }
        }
        return result
    }

    fileprivate func studyDecisions(_ archive: ResearchArchive, scope: String) throws -> [StudyDecision] {
        try checkedDecisions(archive, scope: scope).entries
    }

    fileprivate func recordDecision(_ archive: ResearchArchive, scope: String, claim: String, action: StudyDecision.Action,
                                    text: String, reason: String, after last: UUID?, citations: [Int]?) throws -> [StudyDecision] {
        var decisions = try checkedDecisions(archive, scope: scope)
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let why = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard decisions.entries.last?.id == last, let original = archive.claims.first(where: { $0.id == claim }),
              !original.citations.isEmpty, original.citations.allSatisfy({ id in
                  archive.excerpt(evidence: id) != nil &&
                  archive.evidence?.anchors.contains(where: { $0.claim == claim && $0.evidence == id }) == true
              }),
              action != .revise || !words.isEmpty, (action != .revise && action != .keep) || !why.isEmpty
        else { throw Problem.missing }
        if let citations {
            guard action == .revise, !citations.isEmpty, Set(citations).count == citations.count,
                  Set(citations).isSubset(of: original.citations) else { throw Problem.missing }
        }
        let date = Date()
        let days = action == .tomorrow ? 1 : action == .week ? 7 : 0
        let due = days == 0 ? nil : Calendar.current.date(byAdding: .day, value: days, to: Calendar.current.startOfDay(for: date))
        guard days == 0 || due != nil else { throw Problem.disk }
        decisions.entries.append(.init(id: UUID(), date: date, claim: claim, action: action,
                                       text: action == .revise ? words : "", reason: why, due: due, citations: citations))
        try Task.checkCancellation()
        let file = decisionFile(archive.id, scope: scope)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(decisions).write(to: file, options: Self.options)
        return decisions.entries
    }
}

public extension Episodes {
    struct StudySource: Identifiable, Sendable {
        public let id, title, category, source: String
        public let revision: Int
    }

    func studySources() async throws -> [StudySource] {
        try await library.studyTexts().reversed().map {
            StudySource(id: $0.id, title: $0.title, category: $0.category, source: $0.source, revision: $0.rev)
        }
    }

    /// Show the actual opening paragraphs of a selection before it can be used for a run.
    func studySelection(_ item: StudySource) async throws -> ReadingSample {
        guard let text = try await library.studyTexts().first(where: { $0.id == item.id }),
              text.rev == item.revision, text.title == item.title,
              let body = try text.parts()?.text, !body.isEmpty else { throw LocalLibrary.Problem.missing }
        let passages = LibraryQuestions.chunks(String(body.prefix(4800))).prefix(2).map { String($0.prefix(1200)) }
        let sample = ReadingSample(id: item.id, title: item.title, revision: item.revision, paragraphs: passages)
        guard !passages.isEmpty, await readableSample(sample) else { throw LocalLibrary.Problem.missing }
        return sample
    }
}
