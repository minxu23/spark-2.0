import Foundation

extension SparkBrain {
    /// All identifiers are scoped to an authenticated library and member.
    public struct Scope: Hashable, Codable, Sendable {
        public let space, member: String
        public init(space:String, member:String) {
            self.space = space
            self.member = member
        }
    }

    /// A relation is between observations, not between two article titles.
    public struct Measurement: Codable, Equatable, Sendable {
        public let origin, sample, subject, period, baseline, metric, unit, value: String
        public init(origin:String, sample:String, subject:String, period:String, baseline:String,
                    metric:String, unit:String, value:String) {
            func clean(_ value:String) -> String {
                value.precomposedStringWithCanonicalMapping.trimmingCharacters(in:.whitespacesAndNewlines)
            }
            self.origin = clean(origin); self.sample = clean(sample)
            self.subject = clean(subject); self.period = clean(period)
            self.baseline = clean(baseline); self.metric = clean(metric); self.unit = clean(unit)
            let number = clean(value)
            if number.wholeMatch(of:/[+-]?[0-9]{1,18}(?:\.[0-9]{1,18})?/) != nil,
               let parsed = Decimal(string:number,locale:Locale(identifier:"en_US_POSIX")) {
                self.value = NSDecimalNumber(decimal:parsed).stringValue
            } else { self.value = number }
        }
        var dimensions: [String] { [subject,period,baseline,metric,unit] }
        public enum Relation: String, Codable, Sendable {
            case same = "同一观测", correction = "更正待核", boundary = "口径不同", shared = "共享样本"
            case consistent = "样本标识不同，结果一致，独立性待核", different = "样本标识不同，结果有差异，独立性待核", unknown = "缺少可比条件"
        }
        public func compare(to prior:Self) -> Relation? {
            guard !subject.isEmpty, subject == prior.subject else { return nil }
            let required = dimensions + prior.dimensions + [origin,prior.origin,value,prior.value]
            guard required.allSatisfy({ !$0.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }) else { return .unknown }
            if origin == prior.origin { return self == prior ? .same : .correction }
            guard dimensions == prior.dimensions else { return .boundary }
            guard !sample.isEmpty, !prior.sample.isEmpty else { return .unknown }
            if sample == prior.sample { return .shared }
            return value == prior.value ? .consistent : .different
        }
    }

    /// Only operate on the authorized set, never populate a missing archive by inference.
    public struct Proposal: Identifiable, Sendable {
        public let id, document, revision: String
        public let report: UUID
        public let direct, dependent: Set<String>
        public let reason: String
        public let changedCitation: Bool
        public init(id: String, document: String, revision: String, report: UUID,
                    direct: Set<String>, dependent: Set<String>, reason: String, changedCitation: Bool) {
            self.id = id
            self.document = document
            self.revision = revision
            self.report = report
            self.direct = direct
            self.dependent = dependent
            self.reason = reason
            self.changedCitation = changedCitation
        }
    }

    public static func proposals(source:ResearchEvidence.Source, paragraphs:[String],
                                 in archives:[ResearchArchive]) throws -> [Proposal] {
        guard !source.restricted, !source.external else { return [] }
        let checked = try assess(.received(source,paragraphs:paragraphs),in:archives)
        let direct = Dictionary(uniqueKeysWithValues:checked.impacts.map { ($0.report,$0) })
        var result = [Proposal]()
        for archive in archives {
            try Task.checkCancellation()
            guard !checked.unchanged.contains(archive.id), !checked.withoutEvidenceIndex.contains(archive.id) else { continue }
            if archive.evidence?.sources.contains(where:{ $0.document != source.document && $0.revision == source.revision }) == true,
               archive.evidence?.sources.contains(where:{ $0.document == source.document }) != true { continue }
            let impact = direct[archive.id]
            let targets: Set<String>
            let why: String
            if let impact {
                targets = impact.direct
                why = impact.reason == .relatedEdition ? "同源版本有差异，需回到原始出处核实" : "原引文已变化，需核对旧判断"
            } else {
                guard archive.discovers else { continue }
                // Require the topic and claim to coincide in the same paragraph.
                let ids = paragraphs.filter(archive.relatedTopic).flatMap { archive.matches($0).map(\.id) }
                targets = Set(ids)
                why = "新增段落同时涉及研究问题和原判断，方向待核"
            }
            guard !targets.isEmpty else { continue }
            let affected = archive.versions?.current?.affected(by:targets) ?? targets
            let key = ResearchArchive.fingerprint("proposal",[archive.id.uuidString,source.document,source.revision]+targets.sorted())
            result.append(.init(id:key,document:source.document,revision:source.revision,report:archive.id,
                                direct:targets,dependent:affected.subtracting(targets),reason:why,changedCitation:impact != nil))
        }
        return result
    }

    /// Immutable decision history, not a second copy of the report. A revision points
    /// to a separately generated, verified child. Reading or dismissing never signs it.
    public struct Decisions: Codable, Sendable {
        public struct Entry: Codable, Sendable {
            public let proposal:String
            public let previous, current: UUID
            public let accepted:Bool
            public var reason:String? = nil
            public let at:Date
        }
        public private(set) var entries = [Entry]()
        public let scope: Scope
        public let root: UUID
        public var active: UUID { entries.last?.current ?? root }
        public init(scope:Scope, root:UUID) { self.scope = scope; self.root = root }
        public mutating func decide(_ proposal:Proposal, in scope:Scope, permitted:[String:String],
                                    accepting child:ResearchArchive?, reason:String? = nil, at:Date = .now) throws {
            guard scope == self.scope, active == proposal.report,
                  permitted[proposal.document] == proposal.revision,
                  !entries.contains(where:{ $0.proposal == proposal.id }),
                  at >= (entries.last?.at ?? .distantPast) else { throw ResearchFailure("建议已失效，请重新检查资料。") }
            if let child {
                guard child.inputs?.parent == active, child.versions?.current?.status == .published,
                      child.versions?.signingComplete == true, child.versions?.current?.pending.isEmpty == true,
                      child.versions?.directPending?.isEmpty == true,
                      child.versions?.issues.allSatisfy({ $0.closed }) == true,
                      let graph = child.evidence, !graph.sources.isEmpty,
                      graph.sources.contains(where:{ $0.document == proposal.document && $0.revision == proposal.revision }),
                      graph.sources.allSatisfy({ !$0.restricted && !$0.external && permitted[$0.document] == $0.revision }),
                      graph.anchors.contains(where: { a in
                          a.source > 0 && a.source <= graph.sources.count &&
                              graph.sources[a.source - 1].document == proposal.document
                      })
                else { throw ResearchFailure("请先完成相关章节与导读复核，并检查来源权限。") }
            }
            entries.append(Entry(proposal:proposal.id,previous:active,current:child?.id ?? active,accepted:child != nil,
                                 reason:reason?.trimmingCharacters(in:.whitespacesAndNewlines),at:at))
        }

        public mutating func restore(_ id:UUID, in scope:Scope, accessible:Set<UUID>, at:Date = .now) throws {
            guard self.scope == scope, accessible.contains(id), id != active,
                  entries.contains(where:{ $0.previous == id || $0.current == id }),
                  at >= (entries.last?.at ?? .distantPast) else { throw ResearchFailure("无法恢复此版本，请检查历史记录与访问权限。") }
            entries.append(Entry(proposal:UUID().uuidString,previous:active,current:id,accepted:true,at:at))
        }
    }

    public struct Subjects: Codable, Sendable {
        public struct Alias: Codable, Sendable {
            public let name, topic: String
            public let from, until: Date
            public init(_ name:String, topic:String, from:Date = .distantPast, until:Date = .distantFuture) {
                self.name = name; self.topic = topic; self.from = from; self.until = until
            }
        }
        public var aliases: [Alias] = []
        public var corrections: [String:Set<String>] = [:]
        public init() {}
        public func topics(for document:String, terms:[String], on date:Date) -> Set<String> {
            if let corrected = corrections[document] { return corrected }
            var result = Set<String>()
            for term in terms where !term.isEmpty {
                let matches = Set(aliases.filter {
                    $0.from <= date && date < $0.until && $0.name.caseInsensitiveCompare(term) == .orderedSame
                }.map(\.topic))
                if matches.count == 1 { result.formUnion(matches) }
            }
            return result
        }
    }
}
