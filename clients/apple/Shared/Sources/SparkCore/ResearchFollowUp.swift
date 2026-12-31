import Foundation

/// Opt-in capability bound to one immutable, permission-filtered index.
/// No workspace paths, unrestricted search handle or model transport enter SparkCore.
public struct ResearchFollowUp: Sendable {
    public struct Question: Sendable {
        public let claim, topic, text, gap:String
        public let documents:[String]
        public init(claim:String,topic:String,text:String,gap:String,documents:[String]) {
            self.claim = claim; self.topic = topic; self.text = text; self.gap = gap; self.documents = documents
        }
    }
    public struct Match: Sendable {
        public let document, title, work, text:String
        public let section, offset:Int
        public init(document:String,title:String,work:String,text:String,section:Int,offset:Int) {
            self.document = document; self.title = title; self.work = work
            self.text = text; self.section = section; self.offset = offset
        }
    }
    public typealias Lookup = @Sendable (Question) async throws -> [Match]
    let snapshot:String
    let permits:Set<String>
    let works:[String:String]
    let lookup:Lookup
    public func search(_ question:Question) async throws -> [Match] {
        guard Set(question.documents).isSubset(of:permits) else { throw ResearchFailure("补证目标越权。") }
        let rows = try await lookup(question)
        guard rows.allSatisfy({ permits.contains($0.document) && $0.section > 0 && $0.offset >= 0 &&
            !$0.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && $0.text.count <= 2400 }) else {
            throw ResearchFailure("补证来源越出已授权快照，已停止。")
        }
        return rows
    }

    public init(snapshot:String, permits:Set<String>, works:[String:String], lookup:@escaping Lookup) {
        self.snapshot = snapshot
        self.permits = permits
        self.works = works
        self.lookup = lookup
    }
}

extension ResearchTrace {
    public struct Search:Codable,Sendable,Equatable {
        public let claim, queryDigest:String
        public let additions:[Int]
        public let local:[Int]
    }
    public struct Location:Codable,Sendable,Equatable {
        public let document:String
        public let source, section, offset:Int
    }
}

extension ResearchPipeline {
    func validateScope(_ ids:[String]) throws {
        guard let followUp else { return }
        guard !followUp.snapshot.isEmpty, ids.count == corpus.sources.count,
              !ids.contains(""), Set(ids).count == ids.count, Set(ids).isSubset(of:followUp.permits) else {
            throw ResearchFailure("补证快照与授权不匹配。")
        }
    }

    public func expandedEvidence(for claims:[ResearchArchive.Claim]) throws -> ResearchEvidence {
        let current = expandedCorpus ?? corpus
        guard followUp != nil, current.sources.count == effectiveSourceIDs.count else {
            throw ResearchFailure("研究来源对应关系缺失。")
        }
        let sources = zip(effectiveSourceIDs,current.sources).map {
            ResearchEvidence.Source(id:$0,carrier:followUp?.works[$0],paragraphs:$1.paragraphs)
        }
        return try ResearchEvidence(corpus:current,sources:sources,claims:claims)
    }

    struct Enquiry {
        var asked = Set<String>()
        var found = [String:[Int]]()
        var works = [String:String]()
        var documents = [String]()
        var newest = [String:[Int]]()
        mutating func record(_ ids:[Int], for key:String) -> [Int] {
            var seen = Set(found[key] ?? [])
            let fresh = ids.filter { seen.insert($0).inserted }
            guard !fresh.isEmpty else { return [] }
            found[key,default:[]] += fresh
            newest[key] = Array(fresh.prefix(2))
            return fresh
        }
    }

    /// Search once per distinct gap. Expose fresh material to the critic
    /// before it can be used by an author. Never renumber an existing E ID.
    func investigateGaps(_ items:[Unit], focus:Set<String>, findings:[String:String],
                         decisions:[Resolution], sources:inout Sources,
                         state:inout Enquiry) async throws -> [ResearchCorpus.Passage] {
        guard let followUp else { return [] }
        let start = tracePassages.count
        var gaps = findings
        for row in decisions where [.revise,.pending].contains(row.outcome) {
            gaps[row.claim,default:""] += " "+(row.issue ?? row.reason)
        }
        let ranked = items.filter { gaps[$0.id] != nil }.sorted { a,b in
            if focus.contains(a.id) != focus.contains(b.id) { return focus.contains(a.id) }
            return a.id < b.id
        }
        var known = Dictionary(grouping:tracePassages.values,by:\.text).mapValues { $0.map(\.id).sorted() }
        var jobs = 0
        var additions = [ResearchFollowUp.Match]()
        for item in ranked {
            guard jobs < 4, state.asked.count < 8 else { break }
            guard let gap = gaps[item.id], gap.range(of:"证据|缺|无依据|未证明|不足|验证|必要|反例|对照|未提供|仅|不可|不能|基线|因果|独立|来源",options:.regularExpression) != nil else { continue }
            let key = ResearchArchive.fingerprint("lookup",[item.id,gap])
            guard state.asked.insert(key).inserted else { continue }
            try Task.checkCancellation()
            let documents = item.evidence.compactMap { id -> String? in
                guard let n = tracePassages[id]?.source, state.documents.indices.contains(n-1) else { return nil }
                return state.documents[n-1]
            }
            let query = ResearchFollowUp.Question(claim:item.id,topic:question,text:item.text,gap:gap,documents:documents)
            let matches = try await followUp.search(query)
            jobs += 1
            var added = [Int](), local = [Int]()
            for match in matches {
                if let ids = known[match.text] {
                    if let first = ids.first, !item.evidence.contains(first) { local.append(first) }
                    continue
                }
                if added.count >= 2 { continue }
                // Include only the actual window and retain the physical document
                // identity separately, even if it was also in the first selection.
                let next = start + additions.count + 1
                additions.append(match)
                state.works[match.document] = match.work
                added.append(next)
                known[match.text] = [next]
            }
            let newIDs = state.record(added+local,for:item.id)
            trace.followUps?.append(.init(claim:item.id,queryDigest:key,additions:added,
                local:newIDs.filter { !added.contains($0) }))
        }
        guard !additions.isEmpty else { return [] }
        let updated = try ResearchCorpus(extending:expandedCorpus ?? corpus,documents:&state.documents,additions:additions)
        let all = updated.batches.flatMap { $0 }
        let fresh = Array(all.dropFirst(start))
        for (p,match) in zip(fresh,additions) {
            trace.locations?[p.id] = .init(document:ResearchArchive.fingerprint("document",[match.document]),
                source:p.source,section:match.section,offset:match.offset)
        }
        effectiveSourceIDs = state.documents
        expandedCorpus = updated
        tracePassages = Dictionary(uniqueKeysWithValues:all.map { ($0.id,$0) })
        trace.windows += fresh.map(ResearchTrace.Window.init)
        trace.retained += fresh.map(\.id)
        trace.origins = Self.originMap(updated,ids:state.documents,works:state.works,prior:prior)
        sources = .init(originals:tracePassages,bank:sources.bank+fresh.map(\.id),origins:trace.origins ?? [:])
        return fresh
    }
}

