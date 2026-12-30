import Foundation

extension SparkBrain {
    public enum Intent: String, Codable, Sendable, CaseIterable {
        case information = "新信息", change = "关注变化", challenge = "判断复核", gap = "未决问题"
        case trend = "趋势候选", explore = "探索", milestone = "到期核对", action = "建议行动"
    }
    public struct Signal: Identifiable, Sendable {
        public let scope: Scope
        public let event, version, source, revision, topic, target: String
        public let intent: Intent
        public let observed, received: Date
        public let expires: Date?
        public let basis, baseline, change, uncertainty, next: String
        public let importance: Int
        var group:String { ResearchArchive.fingerprint("event",[scope.space,scope.member,event,topic,target]) }
        public var id:String { ResearchArchive.fingerprint("version",[group,version]) }
        public var protected:Bool { intent == .challenge || intent == .milestone }
        public init(scope:Scope, event:String, version:String, source:String, revision:String,
                    topic:String, intent:Intent, observed:Date, received:Date, expires:Date? = nil,
                    basis:String, baseline:String, change:String, uncertainty:String, next:String,
                    importance:Int = 1, target:String = "") {
            self.scope = scope; self.event = event; self.version = version
            self.source = source; self.revision = revision; self.topic = topic; self.intent = intent; self.target = target
            self.observed = observed; self.received = received; self.expires = expires
            self.basis = basis; self.baseline = baseline; self.change = change
            self.uncertainty = uncertainty; self.next = next; self.importance = max(0,min(importance,5))
        }
    }

    /// No snippets or model output in the preference store. The UI must obtain
    /// fresh authorized inputs for every preview, including after offline use.
    public struct Tracking: Codable, Sendable {
        public enum Status: String, Codable, Sendable {
            case complete, offline, denied, failed, exhausted
        }
        public struct Check: Codable, Sendable, Equatable {
            public let status:Status
            public let at:Date
            public let lastSuccess:Date?
            public let revision:String?
        }
        public enum Ranking: Sendable { case recent, followed, diverse }
        public struct Brief: Sendable {
            public let cards:[Signal]
            public let incomplete:Set<String>
            public let due:[String]
            public let quiet:Bool
            fileprivate let issued:Date, validUntil:Date
            fileprivate let receipts:[String:Check]
        }
        public let scope:Scope
        public var follows = Set<String>()
        public var paused = Set<String>()
        public var less = Set<String>()
        public var personal = false
        public var deadlines = [String:Date]()
        public private(set) var checks = [String:Check]()
        public private(set) var read = Set<String>()
        public private(set) var confirmed = Set<String>()
        public private(set) var later = [String:Date]()
        public private(set) var delivered = Set<String>()
        public init(scope:Scope) { self.scope = scope }

        public mutating func check(_ source:String, status:Status, at:Date, revision:String? = nil) {
            let old = checks[source]
            guard old?.at ?? .distantPast <= at else { return }
            if let old, old.at == at, (old.status != status || old.revision != revision) {
                checks[source] = Check(status:.failed,at:at,lastSuccess:old.lastSuccess,revision:nil)
                return
            }
            checks[source] = Check(status:status,at:at,lastSuccess:status == .complete ? at : old?.lastSuccess,revision:revision)
        }
        public mutating func acknowledge(_ proposal:String, postpone:Date?) {
            if let postpone { later[proposal] = postpone }
            else { read.insert(proposal) }
        }
        public mutating func mark(_ card:Signal, confirm:Bool = false) {
            guard card.scope == scope else { return }
            read.insert(card.id)
            if confirm { confirmed.insert(card.id) }
        }
        public mutating func postpone(_ card:Signal, until:Date) {
            guard card.scope == scope else { return }
            later[card.id] = until
        }
        public mutating func mergeReceipts(_ other:Self) {
            guard scope == other.scope else { return }
            read.formUnion(other.read)
            confirmed.formUnion(other.confirmed)
            delivered.formUnion(other.delivered)
        }
        public func preview(_ input:[Signal], expected:Set<String>, grants:[String:String],
                            at date:Date, freshness:TimeInterval, limit:Int = 5, ranking:Ranking = .followed) -> Brief {
            var failed = expected.filter { source in
                guard let revision = grants[source], !revision.isEmpty, let check = checks[source], check.revision == revision,
                      check.status == .complete, check.at <= date else { return true }
                return date.timeIntervalSince(check.at) > freshness
            }
            let due = deadlines.filter { $0.value <= date && !paused.contains($0.key) }.map(\.key).sorted()
            // A successful check against an older version is not a successful
            // check of the current grant. Never label a coverage gap as quiet.
            let visible = input.filter { $0.scope == scope && $0.received <= date && $0.observed <= date &&
                expected.contains($0.source) && ($0.expires ?? .distantFuture) > date }
            for (key,rows) in Dictionary(grouping:visible,by:\.source) {
                if !rows.contains(where:{ $0.revision == grants[key] }) { failed.insert(key) }
            }
            var latest = [String:Signal]()
            for card in visible {
                guard card.scope == scope, !card.event.isEmpty, !card.version.isEmpty,
                      expected.contains(card.source), !failed.contains(card.source),
                      grants[card.source] == card.revision, card.received <= date, card.observed <= date,
                      !card.basis.isEmpty, !card.change.isEmpty, !card.uncertainty.isEmpty, !card.next.isEmpty,
                      !paused.contains(card.topic) || card.protected else { continue }
                if let old = latest[card.group] {
                    // A late repost cannot overwrite a newer occurrence.
                    if old.protected && !card.protected { continue }
                    if old.protected == card.protected && old.observed > card.observed { continue }
                    if old.observed == card.observed {
                        if old.protected != card.protected { if old.protected { continue } }
                        else if old.received > card.received || (old.received == card.received && old.source <= card.source) { continue }
                    }
                }
                latest[card.group] = card
            }
            let active = latest.values.filter { ($0.expires ?? .distantFuture) > date }
            let pending = active.filter {
                !confirmed.contains($0.id) && ($0.protected || !read.contains($0.id))
                    && (later[$0.id] ?? .distantPast) <= date
            }
            func score(_ item:Signal) -> Int {
                if ranking == .recent { return 0 }
                let explicit = follows.contains(item.topic) ? 4 : 0
                guard ranking == .diverse else { return explicit }
                return explicit + item.importance - (personal && less.contains(item.topic) ? 6 : 0)
            }
            let sorted = pending.sorted { l,r in
                if l.protected != r.protected { return l.protected }
                let a = score(l), b = score(r)
                if a != b { return a > b }
                if l.observed != r.observed { return l.observed > r.observed }
                return l.id < r.id
            }
            var cards = sorted.filter(\.protected)
            var topics = Set(cards.map(\.topic))
            var deferred = [Signal]()
            for card in sorted where !card.protected {
                if ranking == .diverse && !topics.insert(card.topic).inserted { deferred.append(card) }
                else if cards.count < limit { cards.append(card) }
            }
            cards += deferred.prefix(max(0,limit-cards.count))
            return .init(cards:cards,incomplete:failed,due:due,
                         quiet:!expected.isEmpty && failed.isEmpty && due.isEmpty && visible.isEmpty,
                         issued:date,validUntil:date.addingTimeInterval(max(0,freshness)),receipts:checks)
        }

        /// Dry run only. A system notification requires a separate adapter and
        /// an atomic receipt store on the elected device. No scheduling here.
        public mutating func simulate(_ brief:Brief, enabled:Bool, device:String, executor:String,
                                      at date:Date, zone:TimeZone, quietStart:Int, quietEnd:Int,
                                      remaining:Int, cost:Int) -> [String] {
            var calendar = Calendar(identifier:.gregorian)
            calendar.timeZone = zone
            let hour = calendar.component(.hour,from:date)
            let quiet = quietStart <= quietEnd ? (quietStart..<quietEnd).contains(hour)
                : hour >= quietStart || hour < quietEnd
            guard enabled, !quiet, !device.isEmpty, device == executor, cost >= 0, remaining >= cost,
                  brief.issued <= date, date <= brief.validUntil, checks == brief.receipts else { return [] }
            return brief.cards.compactMap { card in
                guard card.scope == scope, let check = checks[card.source], check.status == .complete,
                      date.timeIntervalSince(check.at) <= brief.validUntil.timeIntervalSince(brief.issued),
                      (!paused.contains(card.topic) || card.protected), !read.contains(card.id), !confirmed.contains(card.id), (card.expires ?? .distantFuture) > date,
                      (later[card.id] ?? .distantPast) <= date, delivered.insert(card.id).inserted else { return nil }
                return card.id
            }
        }
    }
}
