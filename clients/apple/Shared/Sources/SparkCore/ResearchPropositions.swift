import Foundation

extension ResearchVersions {
    /// The text lives in the immutable version. These records bind each clause
    /// to that revision, its checked support and the outstanding dispute.
    public struct Proposition: Codable, Sendable {
        public let claim, signature, kind, digest: String
        public let part: Int
        public let evidence: [Int]
        public let dependencies: [String]
        public let objections: [Int]
        public let verified: Bool
    }
    public struct Omission: Codable, Sendable {
        public let claim, reason: String
        public let revision: Int
    }
}

extension ResearchPipeline {
    /// Layout and a change of label cannot discharge an objection. Preserve
    /// operators, signs, decimal points and comparison qualifiers.
    nonisolated static func substance(_ text:String) -> String {
        text.precomposedStringWithCanonicalMapping
            .replacing(/一定成立|必然成立|肯定成立/,with:"必然成立")
            .replacing(/必定|必然|一定会|肯定会/,with:"必然")
            .replacing(/必需条件|必要条件|不可或缺的条件/,with:"必要条件")
            .replacing(/\s+/,with:" ")
            .trimmingCharacters(in:CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn:"。！？")))
    }

    nonisolated static func needsContrast(_ old:Unit, _ current:Unit) -> Bool {
        guard old.text != current.text else { return false }
        if substance(old.text) == substance(current.text) { return true }
        let prior = ResearchArchive.terms(old.text), now = ResearchArchive.terms(current.text)
        guard !prior.isEmpty else { return false }
        return prior.intersection(now).count * 5 >= prior.union(now).count * 4
    }

    struct Contrast:Decodable {
        let before, after:String
        func validates(_ old:Unit, _ current:Unit) -> Bool {
            let a = ResearchPipeline.substance(before), b = ResearchPipeline.substance(after)
            guard a.count >= 2, b.count >= 2, a != b,
                  let left = old.text.range(of:before), let right = current.text.range(of:after),
                  !current.text.contains(before) || !old.text.contains(after) else { return false }
            let prefix = zip(old.text,current.text).prefix { $0 == $1 }.count
            let suffix = zip(old.text.reversed(),current.text.reversed()).prefix { $0 == $1 }.count
            func touches(_ value:String,_ range:Range<String.Index>) -> Bool {
                let start = value.distance(from:value.startIndex,to:range.lowerBound)
                let end = value.distance(from:value.startIndex,to:range.upperBound)
                return start < value.count - min(suffix,value.count-prefix) && end > prefix
            }
            return touches(old.text,left) && touches(current.text,right)
        }
    }

    static func propositions(_ version:Journal.Version, ledger:ProofLedger,
                             decisions:[Resolution], stale:Set<String>) -> [Journal.Proposition] {
        var result = [Journal.Proposition]()
        for item in version.sections.flatMap(\.items) {
            let signature = ResearchTrace.Support.key(item)
            let issues = decisions.filter { $0.claim == item.id && [.pending,.revise].contains($0.outcome) }
            for (n,clause) in clauses(item).enumerated() {
                let proof = ledger.proofs[item.id]?.first { $0.part == n+1 && $0.signature == signature }
                let valid = !stale.contains(item.id) && proof != nil && issues.isEmpty
                result.append(.init(claim:item.id,signature:signature,kind:item.kind,
                    digest:ResearchArchive.fingerprint("clause",[clause]),part:n+1,
                    evidence:valid ? (proof?.alternatives.first ?? []) : [],
                    dependencies:item.dependencies,objections:issues.map(\.evidence),verified:valid))
            }
        }
        return result
    }
}

