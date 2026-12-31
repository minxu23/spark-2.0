import Foundation

extension ResearchTrace {
    /// A carrier, a repeated excerpt and a reviewed observation are three
    /// distinct relations. Never infer independent trials from document count.
    public struct Origin: Codable, Equatable, Sendable {
        public let document:String
        public let work:String?
        public let passage:String
        public let observation, sharedSample:String?

        public enum Relation: String, Sendable {
            case repeated, sharedSample, sameDocument, relatedWork, separateObservation, unknown
        }
        public func relation(to other:Self) -> Relation {
            if passage == other.passage { return .repeated }
            if let a = observation, let b = other.observation {
                if a == b { return .repeated }
                if let sample = sharedSample, let second = other.sharedSample {
                    return sample == second ? .sharedSample : .separateObservation
                }
            }
            if document == other.document { return .sameDocument }
            if let work, work == other.work { return .relatedWork }
            return .unknown
        }
    }
}

extension ResearchPipeline {
    /// A work key is a grouping hint. A reviewed origin can only be inherited
    /// from the exact source revision and passage, never a title match.
    static func originMap(_ corpus:ResearchCorpus, ids:[String], works:[String:String],
                          prior:ResearchArchive?) -> [Int:ResearchTrace.Origin] {
        let graph = prior?.evidence
        let reviews = ObservationReview.current(prior?.originReviews ?? [])
        var result = [Int:ResearchTrace.Origin]()
        var carriers = [Int:(String,String?,String)]()
        for (i,src) in corpus.sources.enumerated() {
            let key = ids.indices.contains(i) ? ids[i] : ""
            let rev = ResearchArchive.fingerprint("revision",src.paragraphs)
            let doc = key.isEmpty ? ResearchArchive.fingerprint("anonymous",[rev]) :
                ResearchArchive.fingerprint("document",[key])
            let work = works[key].flatMap { $0.isEmpty ? nil : ResearchArchive.fingerprint("work",[$0]) }
            carriers[i+1] = (doc,work,rev)
        }
        for p in corpus.batches.flatMap({ $0 }) {
            guard let (doc,work,rev) = carriers[p.source] else { continue }
            let digest = ResearchArchive.fingerprint("passage",[p.text])
            var observation:String?, sample:String?
            if let graph {
                let anchors = graph.anchors.filter { row in
                    guard row.observation != nil, row.digest == digest, row.paragraph == p.paragraph,
                          row.offset == p.offset, graph.sources.indices.contains(row.source-1) else { return false }
                    let source = graph.sources[row.source-1]
                    let key = ResearchArchive.fingerprint("origin-review",[doc,rev,ObservationReview.span(row)])
                    guard let review = reviews[key], review.action == .verified,
                          row.observation == ResearchArchive.fingerprint("observation-v2",[review.origin]) else { return false }
                    return source.document == doc && source.revision == rev && !source.restricted
                }
                if Set(anchors.compactMap(\.observation)).count == 1 {
                    observation = anchors.first?.observation
                    if Set(anchors.map(\.sharedSample)).count == 1 { sample = anchors.first?.sharedSample }
                }
            }
            result[p.id] = .init(document:doc,work:work,passage:digest,observation:observation,sharedSample:sample)
        }
        return result
    }

    nonisolated static func originGuide(_ ids:[Int], sources:Sources) -> String {
        let ordered = Set(ids).sorted()
        var rows = [String]()
        for (i,a) in ordered.enumerated() {
            guard let origin = sources.origins[a] else { continue }
            for b in ordered.prefix(i) {
                guard let other = sources.origins[b] else { continue }
                let label:String
                switch origin.relation(to:other) {
                case .repeated: label = "重复原段或同一观测"
                case .sharedSample: label = "共享样本"
                case .sameDocument: label = "同一文档"
                case .relatedWork: label = "疑似同一作品"
                case .separateObservation: label = "不同观测，仍核验方法"
                case .unknown: continue
                }
                rows.append("E\(a)与E\(b)"+label)
            }
        }
        return rows.isEmpty ? "" : "\n来源关系 "+rows.joined(separator:"，")
    }

    /// Group overlapping evidence once per report. Keep unconfirmed work
    /// links separate from verified observations.
    func relationships(_ body:[Unit]) -> String {
        guard let origins = trace.origins else { return "" }
        let ids = Set(body.flatMap(\.evidence)).sorted()
        var lines = [String]()
        for (title,field) in [("重复原段",{ (a:ResearchTrace.Origin) -> String? in a.passage }),
                              ("同一观测",{ $0.observation }),("共享样本",{ $0.sharedSample }),
                              ("同文档",{ $0.document }),("可能同作品",{ $0.work })] as [(String,(ResearchTrace.Origin)->String?)] {
            var groups = [String:[Int]]()
            for id in ids {
                if let origin = origins[id], let key = field(origin) { groups[key,default:[]].append(id) }
            }
            for group in groups.values.filter({ $0.count > 1 }).sorted(by:{ $0[0] < $1[0] }) {
                lines.append(title+group.map { "E\($0)" }.joined(separator:","))
            }
        }
        return lines.isEmpty ? "" : "\n来源核对线索，勿将多段或多文档直接当作独立复现\n"+lines.joined(separator:" ")
    }
}
