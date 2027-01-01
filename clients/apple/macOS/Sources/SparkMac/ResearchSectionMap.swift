import Foundation

extension ResearchRetrieval {
    /// Use the Markdown hierarchy for navigation only. A heading cannot be a supporting quote
    /// unless it was already part of the exact source passage. No PDF or secondary index read.
    struct SectionMap {
        enum Role: Hashable { case conditions, limits }
        struct Heading {
            let depth: Int
            let words: Set<String>
            let role: Role?
        }
        let paths: [[Heading]]
        init(_ sections:[String]) throws {
            var stack = [Heading](), map = [[Heading]]()
            for line in sections {
                try Task.checkCancellation()
                let prefix = line.prefix(while:{ $0 == "#" })
                if (1...6).contains(prefix.count), line.dropFirst(prefix.count).first == " " {
                    while let last = stack.last, last.depth >= prefix.count { stack.removeLast() }
                    let label = String(line.dropFirst(prefix.count+1).prefix(200)).lowercased()
                    let terms = ResearchIndex.tokens(label)
                    let role: Role?
                    if !terms.isDisjoint(with:["limitation","limitations","failure","failures","caveats","risks"]) ||
                        ["局限","限制","失败","反例","边界"].contains(where:label.contains) { role = .limits }
                    else if !terms.isDisjoint(with:["baseline","baselines","methods","methodology","setup","controls"]) ||
                        ["方法","对照","基线","口径","实验条件"].contains(where:label.contains) { role = .conditions }
                    else { role = nil }
                    stack.append(Heading(depth:prefix.count,words:terms,role:role))
                }
                map.append(stack)
            }
            paths = map
        }

        func role(_ passage:ResearchIndex.Passage, terms:Set<String>, words:Set<String>) -> Role? {
            guard passage.section > 0, passage.section <= paths.count else { return nil }
            let path = paths[passage.section-1]
            // A generic heading in another subtree is not enough. Match the question
            // in the body or its heading ancestry before reserving a comparison slot.
            guard !words.isDisjoint(with:terms) || path.contains(where:{ !$0.words.isDisjoint(with:terms) })
            else { return nil }
            return path.reversed().compactMap(\.role).first
        }
    }
}
