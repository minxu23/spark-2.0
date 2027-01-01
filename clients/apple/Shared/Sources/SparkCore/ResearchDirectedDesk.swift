import Foundation

extension ResearchPipeline {
    /// Keep the verifier's findings separate from the editor's decisions.
    /// A missing verdict cannot become an instruction to rewrite the evidence.
    struct EditorialOrder {
        enum Finding {
            case revision(String)
            case objection(Resolution)
            case waiting(String)
            case premise(String)

            var text:String {
                switch self {
                case .revision(let reason), .waiting(let reason), .premise(let reason): return reason
                case .objection(let row):
                    return "核对E\(row.evidence)「\(row.issue ?? row.basis)」 \(row.reason)"
                }
            }
        }
        let target:Unit
        var findings:[Finding] = []
        var requested:[Int] = []
        var candidates:[Int] = []
        var retrieved:[Int] = []
        var challenge:String?

        var frozen:Bool { findings.contains { if case .waiting = $0 { return true }; return false } }
        var reviewerConditions:[Int] {
            findings.indices.compactMap { i in if case .revision = findings[i] { return i+1 }; return nil }
        }
        var revisionReasons:[String] {
            findings.compactMap { if case .revision(let reason) = $0 { return reason }; return nil }
        }
        func accepts(_ resolved:[Int]?) -> Bool {
            let required = reviewerConditions
            guard required.count > 1 || resolved != nil else { return true }
            return (resolved ?? []).sorted() == required
        }
        static func numbered(_ values:[String]) -> String {
            values.enumerated().map { "条件\($0.offset+1) "+$0.element }.joined(separator:"\n")
        }

        var action:Journal.Resolution.Action {
            var investigate = false
            for item in findings {
                switch item {
                case .waiting, .premise: return .deferClaim
                case .objection(let row):
                    if row.outcome == .pending { return .deferClaim }
                    investigate = true
                case .revision: break
                }
            }
            return investigate ? .investigate : .narrow
        }
        var evidence:[Int] { Set(requiredEvidence + candidates).sorted() }
        var requiredEvidence:[Int] {
            var ids = Set(target.evidence + requested + retrieved)
            for case .objection(let row) in findings { ids.insert(row.evidence) }
            return ids.sorted()
        }
        var requirements:[String] { findings.map(\.text) }
        var instructions:String {
            Self.numbered(requirements) + (challenge.map { "\n作者质疑（须独立核验）"+$0 } ?? "")
        }
        var decision:Journal.Resolution {
            .init(id:target.id,action:action,reason:requirements.joined(separator:"；"),requirements:requirements)
        }

        func record(_ result:String,closed:Bool,into journal:inout Journal) {
            let verdict:Journal.Resolution = closed && challenge != nil
                ? .init(id:target.id,action:.reject,reason:instructions,requirements:requirements) : decision
            journal.issues.append(.init(target:target,objection:instructions,decision:verdict,result:result,closed:closed))
        }
    }

    struct EditorialDesk {
        typealias Orders = [String:EditorialOrder]
        private(set) var assigned = Orders()
        private(set) var deferred = Orders()
        var frozen:Set<String> { Set(deferred.values.filter(\.frozen).map { $0.target.id }) }
        private var challenged = Set<String>()
        private var history = [String:Set<Revision>]()

        struct Revision:Hashable {
            let text:String
            let evidence:[Int]
            init(_ item:Unit) {
                text = ResearchPipeline.substance(item.text)
                evidence = Set(item.evidence).sorted()
            }
        }

        /// An issue can be closed only against the same objection and source span.
        private func confirmation(_ order:EditorialOrder, decisions:[Resolution], ledger:ProofLedger) -> String? {
            guard let reason = ledger.reasons[order.target.id] else { return nil }
            var results = [String]()
            for finding in order.findings {
                switch finding {
                case .waiting, .premise: return nil
                case .revision: results.append(reason)
                case .objection(let old):
                    guard let result = decisions.first(where:{
                        $0.claim == old.claim && $0.evidence == old.evidence &&
                        $0.basis == old.basis && $0.issue == old.issue
                    }), [.addressed,.incomparable,.duplicate].contains(result.outcome) else { return nil }
                    results.append("E\(result.evidence) \(result.outcome.rawValue) "+result.reason)
                }
            }
            return EditorialOrder.numbered(results)
        }

        mutating func decide(_ version:Journal.Version, findings:[String:String], decisions:[Resolution],
                             ledger:ProofLedger, journal:inout Journal) -> Orders {
            let items = version.sections.flatMap(\.items)
            let parked = deferred
            deferred = deferred.filter { $0.value.frozen }
            var orders = Orders()
            for item in items where deferred[item.id] == nil {
                var order = EditorialOrder(target:item)
                if let reason = findings[item.id] {
                    // Carry the original demands when a second review introduces
                    // another issue. A new reason alone is not a receipt.
                    let prior = assigned[item.id] ?? parked[item.id]
                    let original = prior?.revisionReasons ?? []
                    order.findings += original.map(EditorialOrder.Finding.revision)
                    if ledger.unverified.contains(item.id) { order.findings.append(.waiting(reason)) }
                    else if !original.contains(reason) { order.findings.append(.revision(reason)) }
                } else if let parked = parked[item.id], !parked.revisionReasons.isEmpty {
                    order.findings += parked.revisionReasons.map(EditorialOrder.Finding.revision)
                }
                for row in decisions where row.claim == item.id && [.revise,.pending].contains(row.outcome) {
                    order.findings.append(.objection(row))
                }
                if let prior = assigned[item.id] ?? parked[item.id], !prior.findings.contains(where:{ if case .premise = $0 { return true }; return false }) {
                    if order.findings.isEmpty, let receipt = confirmation(prior,decisions:decisions,ledger:ledger) {
                        prior.record(receipt,closed:true,into:&journal)
                    } else {
                        if order.findings.isEmpty { order.findings.append(.waiting("原退修条件缺少复核结果。")) }
                        prior.record(order.instructions,closed:false,into:&journal)
                    }
                }
                guard !order.findings.isEmpty else { continue }
                if order.action == .deferClaim {
                    deferred[item.id] = order
                    order.record("待查证，保留原判断，不交给作者重写。",closed:false,into:&journal)
                } else {
                    orders[item.id] = order
                }
            }
            assigned = [:]
            blockDependents(version,orders:&orders,journal:&journal)
            return orders
        }

        private mutating func blockDependents(_ version:Journal.Version, orders:inout Orders, journal:inout Journal) {
            let blocked = version.affected(by:Set(deferred.keys))
            for item in version.sections.flatMap(\.items) where blocked.contains(item.id) && deferred[item.id] == nil {
                let parents = item.dependencies.filter(blocked.contains).joined(separator:"、")
                var order = orders.removeValue(forKey:item.id) ?? EditorialOrder(target:item)
                order.findings.append(.premise("依赖的判断 \(parents) 尚未核定。"))
                order.record("等待前提确认。",closed:false,into:&journal)
                deferred[item.id] = order
            }
        }

        func pending(_ orders:Orders) -> [String] {
            let all = deferred.merging(orders) { held,_ in held }
            return all.keys.sorted().compactMap { id in all[id].map { id+" "+$0.instructions } }
        }

        /// Stop an unchanged or oscillating claim without discarding other useful edits.
        mutating func accept(_ proposed:[Part], from version:Journal.Version, orders:Orders,
                             challenges:[String:String] = [:], failures:[String:String] = [:],
                             journal:inout Journal) -> [Part] {
            var active = orders
            for item in proposed.flatMap(\.items) {
                guard var order = active[item.id] else { continue }
                if let explanation = challenges[item.id], challenged.insert(item.id).inserted {
                    order.challenge = explanation
                    active[item.id] = order
                    continue
                }
                history[item.id,default:[]].insert(Revision(order.target))
                if history[item.id]?.contains(Revision(item)) == true {
                    let reason = failures[item.id] ?? "退修回到已有表述和依据，保留最近版本，仍须核查。"
                    order.findings.append(.waiting(reason))
                    order.record(reason,closed:false,into:&journal)
                    deferred[item.id] = order
                    active[item.id] = nil
                }
            }
            blockDependents(version,orders:&active,journal:&journal)
            assigned = active
            var result = version.sections
            let edits = Dictionary(uniqueKeysWithValues:proposed.flatMap(\.items).map { ($0.id,$0) })
            for i in result.indices {
                result[i].items = result[i].items.map { item in
                    guard active[item.id] != nil, let next = edits[item.id] else { return item }
                    history[item.id,default:[]].insert(Revision(next))
                    return next
                }
            }
            return result
        }
    }
}

extension ResearchPipeline {
    static let editRoom = 23000

    /// Search only originals admitted to this run. A supplementary passage
    /// is a candidate, not a proof. The new claim must cite it and be rechecked.
    static func supplement(_ orders:EditorialDesk.Orders, sources:Sources) -> EditorialDesk.Orders {
        guard !orders.isEmpty else { return orders }
        let index = sources.bank.compactMap { id -> (Int,Set<String>)? in
            guard let p = sources.originals[id] else { return nil }
            return (id,ResearchArchive.terms(p.text))
        }
        return orders.mapValues { order in
            var result = order
            let refs = order.revisionReasons.joined(separator:" ").matches(of:/E([1-9][0-9]*)/)
            let explicit = Set(refs.compactMap { Int($0.1) })
            result.requested = explicit.intersection(sources.bank).sorted()
            let required = Set(result.requiredEvidence)
            let clues = ResearchArchive.terms(order.requirements.joined(separator:" "))
            let subject = ResearchArchive.terms(order.target.text)
            var seen = Set(required.compactMap { sources.originals[$0]?.text })
            let best:[(Int,Int)] = index.compactMap { id,words in
                guard !required.contains(id) else { return nil }
                let match = clues.intersection(words).count
                let relevance = subject.intersection(words).count
                guard match >= 2 && relevance > 0 else { return nil }
                return (id,3*match + relevance)
            }.sorted { $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 > $1.1 }
            var origins = Set<Int>()
            for (id,_) in best {
                guard let p = sources.originals[id], !origins.contains(p.source), seen.insert(p.text).inserted else { continue }
                var proposal = result
                proposal.candidates.append(id)
                let packet = try? editContext([order.target],orders:[order.target.id:proposal],sources:sources)
                guard let packet, packet.count <= editRoom else { continue }
                result = proposal
                origins.insert(p.source)
                if result.candidates.count == 2 { break }
            }
            return result
        }
    }

    static func editContext(_ batch:[Unit], orders:EditorialDesk.Orders, sources:Sources) throws -> String {
        var ids = Set<Int>()
        let jobs = try batch.map { item -> String in
            guard let order = orders[item.id], order.target == item, order.action != .deferClaim,
                  !order.evidence.isEmpty, order.evidence.allSatisfy({ sources.originals[$0] != nil }) else {
                throw ResearchFailure("无法定位本版退修目标或所需原段。")
            }
            ids.formUnion(order.evidence)
            let action = order.action == .investigate ? "对照反证" : "限定判断"
            let options = order.candidates.isEmpty ? "" : "，其中另检候选 \(order.candidates) 须先查证"
            let additions = order.retrieved.isEmpty ? "" : "，新增待核原段 \(order.retrieved)"
            return item.proof+originGuide(order.evidence,sources:sources)+additions+"\n"+action+"，可用 E 号 \(order.evidence)"+options+"\n"+order.instructions
        }
        return jobs.joined(separator:"\n")+"\n原文\n"+sources.text(ids.sorted())
    }

    /// Pack against the rendered size, including every disputed passage.
    /// Leave a single oversize item untouched and let the desk defer it.
    static func editPackets(_ items:[Unit], orders:EditorialDesk.Orders, sources:Sources,
                            room:Int = editRoom) throws -> [[Unit]] {
        var batches = [[Unit]](), packet = [Unit]()
        for item in items {
            let next = packet + [item]
            let size = try editContext(next,orders:orders,sources:sources).count
            if !packet.isEmpty && (next.count > 9 || size > room) {
                batches.append(packet)
                packet = []
            }
            packet.append(item)
        }
        if !packet.isEmpty { batches.append(packet) }
        return batches
    }
}
