import Foundation
import SparkCore

enum ResearchCalibration {
    struct Candidate: Sendable {
        let article: ReviewScope.Material
        let key: String
        let claims: [ResearchArchive.Claim]
        let score: Int
        let passage: String
    }
    struct Selection: Sendable {
        let candidates: [Candidate]
        let affected: Set<String>
        let missing: Int
        var overLimit = 0
    }

    /// An article can have more than six claims. Each approval covers just
    /// the listed claims and the displayed windows, never the whole document.
    static func evaluate(_ note: ResearchArchive, articles: [Article],
                         location: LibraryLocation? = nil, hidden: Set<String> = [], preferred:String? = nil) -> Selection {
        var visible = articles.filter { !hidden.contains($0.id) }
        let loaded = Set(visible.map(\.id))
        if let location {
            for id in note.inputs?.ids ?? [] where !loaded.contains(id) && !hidden.contains(id) {
                if let article = LocalLibrary.researchNote(id,at:location) { visible.append(article) }
            }
        }
        var records = [(ReviewScope.Material, ResearchEvidence.Source)]()
        var paragraphs = [String:[String]]()
        for article in visible where TopicSearch.eligible(article) {
            if Task.isCancelled { return Selection(candidates:[],affected:[],missing:0) }
            guard ReviewPermission.forArticle(article, localLibrary:true) == .modelAllowed else { continue }
            let record = ReviewScope.Material(article,localLibrary:true)
            guard !record.withheld else { continue }
            let source = record.evidenceSource
            records.append((record, source))
            paragraphs[source.document] = record.paragraphs
        }
        let delta = note.evidence?.compare(records.map(\.1), version:note.versions?.current, paragraphs:paragraphs)
        let blocked = delta?.unavailable ?? []
        let priorIDs = Set(note.evidence?.sources.map(\.document) ?? [])
        var found = [Candidate]()
        var overLimit = 0
        for (record, source) in records where !source.restricted {
            if Task.isCancelled { break }
            let directIDs = delta?.dependencies[source.document] ?? []
            if let delta, directIDs.isEmpty && !delta.added.contains(source.document) { continue }
            let key = ResearchArchive.fingerprint(record.id,record.paragraphs)
            if note.baseline.contains(key) { continue }
            let summary = record.title + " " + record.summary
            let related = note.relatedTopic(summary)
            let direct = note.claims.filter { directIDs.contains($0.id) }
            // A review consumes (document version, claim). Keep all matching
            // paragraphs together, including late contrary evidence.
            var matches = direct.isEmpty ? note.matches(summary,excludingReviewedFor:key) : direct
            var hits = [(String, Set<String>)]()
            if direct.isEmpty && note.discovers {
                var seen = Set(matches.map(\.id))
                for paragraph in record.paragraphs where related || note.relatedTopic(paragraph) {
                    let claims = note.matches(paragraph,excludingReviewedFor:key)
                    guard !claims.isEmpty else { continue }
                    hits.append((paragraph,Set(claims.map(\.id))))
                    matches.append(contentsOf:claims.filter { seen.insert($0.id).inserted })
                }
            }
            let batch = note.remaining(matches.filter { !blocked.contains($0.id) }, for:key)
            let discovery = matches.isEmpty && related && note.unseen(key) && blocked.isEmpty
            guard !batch.isEmpty || discovery else { continue }
            let selected = Array(batch.prefix(6))
            let score = (directIDs.isEmpty ? 0 : 100) + (related ? 10 : 0) + selected.count + (preferred == record.id ? 200 : 0)
            let anchors = note.evidence?.anchors.filter { link in
                selected.contains { $0.id == link.claim } && link.source > 0 &&
                    link.source <= (note.evidence?.sources.count ?? 0)
            } ?? []
            let targets = anchors.filter { link in
                guard let prior = note.evidence?.sources[link.source-1] else { return false }
                return prior.document == source.document ||
                    (!priorIDs.contains(source.document) && source.carrier != nil && source.carrier == prior.carrier)
            }
            let ids = Set(selected.map(\.id))
            let relevant = hits.compactMap { ids.isDisjoint(with:$0.1) ? nil : $0.0 }
            let passage:String
            if targets.isEmpty {
                passage = (relevant.isEmpty ? record.paragraphs : relevant).joined(separator:"\n")

            } else {
                passage = note.evidence?.singleCorrection(record.paragraphs,document:source.document,targets:targets)
                    ?? windows(record.paragraphs, anchors:targets)
            }
            guard !passage.isEmpty else { continue }
            guard split(passage) != nil else { overLimit += 1; continue }
            found.append(Candidate(article:record, key:key, claims:selected, score:score, passage:passage))
        }
        found.sort { $0.score == $1.score ? $0.key < $1.key : $0.score > $1.score }
        return Selection(candidates:Array(found.prefix(12)), affected:delta?.affected ?? [],
                         missing:delta?.missing.count ?? 0, overLimit:overLimit)
    }

    /// Overlap preserves an entire admissible quotation at a hard boundary.
    static func split(_ text:String) -> [String]? {
        guard !text.isEmpty else { return nil }
        var result = [String]()
        var remaining = text[...]
        while !remaining.isEmpty {
            guard result.count < 8 else { return nil }
            let next = remaining.prefix(12000)
            result.append(String(next))
            if next.endIndex == remaining.endIndex { break }
            remaining = remaining.dropFirst(next.count - 400)
        }
        return result
    }

    static func windows(_ paragraphs:[String], anchors:[ResearchEvidence.Anchor]) -> String {
        // A valid old paragraph number can now point at a new preface.
        // No position is trustworthy after its fingerprint stops matching.
        if !anchors.isEmpty && anchors.allSatisfy({ $0.matches(paragraphs) }) { return "" }
        return paragraphs.joined(separator:"\n\n")
    }

    static func cloudAllowed(_ note: ResearchArchive, loaded: Set<String>) -> Bool {
        guard let inputs = note.inputs, inputs.localOnlyIDs?.isEmpty != false else { return false }
        return Set(inputs.ids).isSubset(of:loaded)
    }

    /// Re-read the original dependencies immediately before sending any old conclusion.
    static func permitted(_ note: ResearchArchive, claims: [ResearchArchive.Claim],
                          location: LibraryLocation, hidden: Set<String>) -> Bool {
        guard let inputs = note.inputs else { return false }
        let ids = inputs.ids
        guard let graph = note.evidence else {
            // Old archives only have whole-source fingerprints. Revalidate all local inputs.
            guard !ids.isEmpty || !inputs.references.isEmpty else { return false }
            return ids.allSatisfy { id in
                guard !hidden.contains(id), let article = LocalLibrary.researchNote(id,at:location),
                      ReviewPermission.forArticle(article,localLibrary:true) == .modelAllowed,
                      ResearchInspection.access(article) == .normal else { return false }
                return note.baseline.contains(ResearchArchive.fingerprint(id,article.sections))
            }
        }
        let wanted = Set(claims.map(\.id))
        for link in graph.anchors where wanted.isEmpty || wanted.contains(link.claim) {
            guard link.source > 0, link.source <= graph.sources.count else { return false }
            let source = graph.sources[link.source-1]
            if source.external { continue }
            guard link.source <= ids.count else { return false }
            let id = ids[link.source-1]
            guard !hidden.contains(id), let article = LocalLibrary.researchNote(id,at:location),
                  ReviewPermission.forArticle(article,localLibrary:true) == .modelAllowed,
                  ResearchInspection.access(article) == .normal,
                  ResearchEvidence.Source(id:article.sparkID ?? article.id,carrier:nil,paragraphs:[]).document == source.document
            else { return false }
        }
        return true
    }
}
