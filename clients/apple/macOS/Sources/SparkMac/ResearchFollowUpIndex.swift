import Foundation
import SparkCore

extension ResearchIndex {
    /// The caller supplies a frozen local allow-list, never a set inferred
    /// from a search result. This adapter has no network or model dependency.
    nonisolated func followUp(snapshot:String, allowed:Set<String>, selected:[String]) async throws -> ResearchFollowUp {
        let selectedIDs = Set(selected)
        let all = segments.flatMap(\.items)
        let records = all.filter { allowed.contains($0.id) &&
            !$0.hasNotes && $0.remark.isEmpty && $0.excerpts.isEmpty &&
            ReviewPermission.forArticle($0,localLibrary:true) == .modelAllowed &&
            ResearchInspection.access($0) == .normal }
        let permits = Set(records.map(\.id))
        let local = Dictionary(records.filter { selectedIDs.contains($0.id) }.map { ($0.id,$0) },
                               uniquingKeysWith:{ first,_ in first })
        guard permits.count == records.count, selectedIDs.isSubset(of:permits) else {
            throw ResearchFailure("入选资料已不在可用快照中。")
        }
        let scoped = records.count == all.count ? self : try await Self.build(records)
        let works = local.mapValues(Self.work)
        return ResearchFollowUp(snapshot:snapshot,permits:permits,works:works) { job in
            try Task.checkCancellation()
            let text = String(job.text.prefix(220))
            let gap = String(job.gap.prefix(150))
            let topic = Self.tokens(text), need = Self.tokens(gap)
            let target = ResearchDirection(job.topic)
            let focus = topic.intersection(need).sorted()
            let names = text.matches(of:/[a-zA-Z][a-zA-Z0-9_-]{2,}/).map { String($0.0) }
            let terms = Array((names + focus).prefix(10))
            let check = [target.beneficiary ?? "",target.subject,terms.joined(separator:" "),gap].joined(separator:" ")
            var nearby = [(Int,ResearchFollowUp.Match)]()
            for id in Set(job.documents).sorted() {
                guard let a = local[id] else { continue }
                for window in try Self.passages(a) {
                    let words = Self.tokens(Self.prose(window.text))
                    let overlap = words.intersection(topic).count
                    let extra = words.intersection(need).count
                    guard overlap >= 2, extra > 0, let match = Self.checkedMatch(a,window) else { continue }
                    nearby.append((2*extra+overlap,match))
                }
            }
            let hits = try await scoped.search(check,terms:terms,limit:20,rerank:0,explicitTerms:true)
            var distant = [ResearchFollowUp.Match]()
            for hit in hits where permits.contains(hit.article.id) && !selectedIDs.contains(hit.article.id) {
                let words = Self.tokens(Self.prose(hit.passage.text))
                guard topic.intersection(words).count >= 2, !need.intersection(words).isEmpty,
                      let match = Self.checkedMatch(hit.article,hit.passage) else { continue }
                distant.append(match)
            }
            let adjacent = nearby.sorted { a,b in
                a.0 == b.0 ? (a.1.document,a.1.section,a.1.offset) < (b.1.document,b.1.section,b.1.offset) : a.0 > b.0
            }.map(\.1)
            return Array(distant.prefix(1)) + Array(adjacent.prefix(5)) + Array(distant.dropFirst().prefix(2))
        }
    }

    private nonisolated static func checkedMatch(_ a:Article,_ p:Passage) -> ResearchFollowUp.Match? {
        guard p.section > 0, p.offset >= 0, p.endSection >= p.section, p.endSection <= a.sections.count,
              p.text.count <= 2400, !p.text.isEmpty,
              a.sections[(p.section-1)..<p.endSection].joined(separator:"\n\n").dropFirst(p.offset).hasPrefix(p.text)
        else { return nil }
        return .init(document:a.id,title:a.title,work:work(a),text:p.text,section:p.section,offset:p.offset)
    }
}
