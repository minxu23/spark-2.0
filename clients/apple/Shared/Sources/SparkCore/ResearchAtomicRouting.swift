import Foundation

extension ResearchPipeline {
    static func verdictBatches<T>(_ packets:[[T]], width:Int) -> [[T]] {
        packets.flatMap { packet in
            stride(from:0,to:packet.count,by:width).map { Array(packet[$0..<min($0+width,packet.count)]) }
        }
    }

    private struct CounterRouteReply: Decodable {
        struct Entry: Decodable {
            let cardID: String
            let claims: [String]
        }
        let routes: [Entry]
    }

    /// Use one independent routing pass rather than asking the critic to
    /// justify a Cartesian product. A route is never itself a verdict.
    func routeCounters(_ cards: [AtomicCounterCard], to items: [Unit], bank: SentenceBank,
                       ask: @escaping Ask, progress: @escaping Progress) async throws -> [String:Set<String>] {
        var routes = [String:Set<String>]()
        guard !cards.isEmpty else { return routes }
        let all = Set(items.map(\.id))
        for card in cards {
            let direct = items.filter { $0.evidence.contains(card.passage) }.map(\.id)
            routes[card.id] = cards.count <= 3 || items.count <= 2 ? all : Set(direct)
        }
        if cards.count <= 3 || items.count <= 2 { return routes }
        let schema = """
        {"type":"object","properties":{"routes":{"type":"array","items":{"type":"object","properties":{"cardID":{"type":"string"},"claims":{"type":"array","items":{"type":"string"}}},"required":["cardID","claims"],"additionalProperties":false}}},"required":["routes"],"additionalProperties":false}
        """
        // Cards the routing pass itself placed. A shared passage is not a match.
        var matched = Set<String>()
        // Each packet sees every claim in its block. Never lose an ambiguous
        // counter just because the routing model returned bad IDs.
        var jobs = [(context:String, permitted:Set<String>, packet:[AtomicCounterCard])]()
        for block in try Self.packets(items,room:11000,render:{ $0.proof }) {
            let body = block.map(\.proof).joined(separator:"\n")
            let permitted = Set(block.map(\.id))
            let groups = try Self.packets(cards,room:22000-body.count) { $0.rendered(using:bank) }
            for packet in groups {
                let context = body + "\n待分配的反证\n" + packet.map { $0.rendered(using:bank) }.joined(separator:"\n")
                jobs.append((context,permitted,packet))
            }
        }
        // Packets are independent: each only adds claims to its own cards.
        let answers: [[CounterRouteReply.Entry]] = try await independent(Array(jobs.indices), update:{ _ in }) { [jobs] i in
            let job = jobs[i]
            do {
                return try await self.request(.consistency, """
                        逐张判断本批 X 反证可能改变哪些 C 判断。包括共同前提、跨章推论、同源重复和适用条件。
                        每个 X 恰好一行，可给多个相关 C。拿不准就列出，交给审阅者。确认与本批所有判断都无关时 claims 给空数组。
                        仅返回 {"routes":[{"cardID":"X1","claims":["C1.1"]}]}。
                        """,job.context,ask,progress,detail:"分配反证",counterIDs:job.packet.map(\.id),jsonSchema:schema) { raw in
                        let reply = try self.proseAnswer(CounterRouteReply.self,raw)
                        try Journal.checkTargets(reply.routes.map(\.cardID),expected:job.packet.map(\.id))
                        guard reply.routes.allSatisfy({ Set($0.claims).isSubset(of:job.permitted) }) else {
                            throw ResearchFailure("反证只能关联本批判断编号。")
                        }
                        return reply.routes
                    }
            } catch let error where (error as? ResearchFailure)?.invalidResponse == true || error is OutputTruncated {
                return job.packet.map { CounterRouteReply.Entry(cardID:$0.id,claims:Array(job.permitted)) }
            }
        }
        for entry in answers.joined() {
            routes[entry.cardID,default:[]].formUnion(entry.claims)
            if !entry.claims.isEmpty { matched.insert(entry.cardID) }
        }
        // A card that matched nothing anywhere is not closed by routing:
        // every claim gets it.
        // A contradiction is never left to the router: one wrong route would
        // hide it from the claim it overturns.
        for card in cards where !matched.contains(card.id) || card.relation == .contradicts { routes[card.id] = all }
        guard routes.count == cards.count, routes.values.allSatisfy({ !$0.isEmpty }) else {
            throw ResearchFailure("反证未全部分配，不能签发。")
        }
        return routes
    }

    /// Preserve every counter in the writer's early evidence packet. Split
    /// facts alongside them so a long card list cannot erase the entire set.
    struct WritingPacket {
        let facts: [AtomicFactCard]
        let counters: [AtomicCounterCard]
    }

    static func writingPackets(_ facts: [AtomicFactCard], counters: [AtomicCounterCard], bank: SentenceBank) throws -> [WritingPacket] {
        let groups = try packets(counters,room:7600) { $0.rendered(using:bank) }
        var pieces = try packets(facts,room:groups.isEmpty ? 17000 : 14500) { $0.rendered(using:bank) }
        guard !pieces.isEmpty else { throw ResearchFailure("本章没有可写事实。") }
        while pieces.count < groups.count {
            guard let i = pieces.indices.max(by:{ pieces[$0].count < pieces[$1].count }), pieces[i].count > 1 else { break }
            let rows = pieces.remove(at:i)
            let half = rows.count/2
            pieces.insert(contentsOf:[Array(rows.prefix(half)),Array(rows.dropFirst(half))],at:i)
        }
        return (0..<max(pieces.count,groups.count)).map { i in
            WritingPacket(facts:pieces[i % pieces.count], counters:groups.isEmpty ? [] : groups[i % groups.count])
        }
    }

    /// A read-only extract for the unreviewed edition. Formal publication
    /// always recomputes the lead from reviewed text and cross-checks it.
    static func draftFront(_ chapters: [Part], question: String) -> Front {
        var summary = [Front.Line](), insights = [Front.Line]()
        for part in chapters {
            guard let lead = part.items.first else { continue }
            summary.append(.init(title:nil,kind:lead.kind,text:lead.text,claims:[lead.id]))
            if let insight = part.items.dropFirst().first(where:{ $0.analysis != nil }) ?? part.items.dropFirst().first {
                insights.append(.init(title:part.title,kind:insight.kind,text:insight.text,claims:[insight.id]))
            }
        }
        return Front(title:question,summary:summary,insights:insights)
    }
}
