import CryptoKit
import Foundation

public enum InvestmentClock {
    static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    public static func day(_ moment: Int, in zone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = calendar.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: TimeInterval(moment)))
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}

/// The frozen text of a material: the body, then the summary after a record separator.
public struct InvestmentText: Equatable, Sendable {
    static let separator = "\u{1E}"
    public let body: String
    public let summary: String

    public init(body: String, summary: String = "") {
        self.body = Self.clean(body)
        self.summary = Self.clean(summary)
    }

    public init(_ frozen: String) {
        let parts = frozen.split(separator: Character(Self.separator), maxSplits: 1, omittingEmptySubsequences: false)
        body = parts.first.map(String.init) ?? ""
        summary = parts.count > 1 ? String(parts[1]) : ""
    }

    private static func clean(_ text: String) -> String {
        SparkText.normalizeLineEndings(text).replacingOccurrences(of: separator, with: "")
            .replacingOccurrences(of: "\0", with: "")
    }

    public var frozen: String { summary.isEmpty ? body : body + Self.separator + summary }
    public var digest: String { Self.digest(frozen) }

    public static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    public func paragraphs(_ section: String) -> [String] { SparkText.paragraphs(section == "summary" ? summary : body) }

    /// PDF pages are separated by form feeds, so a page keeps its number even when it holds no text.
    public var pages: [String] { body.split(separator: "\u{0C}", omittingEmptySubsequences: false).map(String.init) }

    /// Returns nil when the position is outside this text. A similar passage is never used instead.
    public func quote(_ position: InvestmentValue) -> String? {
        var text: String
        if let page = position["page"]?.integer {
            guard pages.indices.contains(page - 1) else { return nil }
            text = pages[page - 1]
        } else if let index = position["paragraph"]?.integer {
            let blocks = paragraphs(position.text("section"))
            guard blocks.indices.contains(index) else { return nil }
            if let last = position["through"]?.integer {
                guard blocks.indices.contains(last), last >= index else { return nil }
                return blocks[index...last].joined(separator: "\n\n")
            }
            text = blocks[index]
        } else if position["ms"] != nil {
            return body
        } else { return nil }
        if let start = position["start"]?.integer, let end = position["end"]?.integer {
            let scalars = text.unicodeScalars
            guard 0 <= start, start < end, end <= scalars.count else { return nil }
            let from = scalars.index(scalars.startIndex, offsetBy: start)
            text = String(scalars[from..<scalars.index(from, offsetBy: end - start)])
        }
        return text
    }

    /// What stays readable of a withdrawn text: one passage, and all of them together.
    static let longestPassage = 2000, allPassages = 20_000

    /// The whole paragraph or page around a quote, for reading once the text is gone. A long one is cut around the quote.
    /// A place in a recording has no such passage.
    public func passage(_ position: InvestmentValue) -> String? {
        guard position["page"] != nil || position["paragraph"] != nil,
              let text = quote(position.setting("start", nil).setting("end", nil)) else { return nil }
        let scalars = Array(text.unicodeScalars), limit = Self.longestPassage
        guard scalars.count > limit else { return text }
        let start = position["start"]?.integer ?? 0, end = position["end"]?.integer ?? 0
        let first = max(0, min(start - max(0, limit - (end - start)) / 2, scalars.count - limit))
        var kept = String.UnicodeScalarView()
        kept.append(contentsOf: scalars[first..<first + limit])
        return (first > 0 ? "…" : "") + String(kept) + (first + limit < scalars.count ? "…" : "")
    }
}

public enum InvestmentOutcome: String, Sendable {
    /// No figure has been recorded yet.
    case empty
    case untriggered, unverified, triggered
    /// Counting evidence, then waiting for the person responsible.
    case counting, ready
    case manual

    var reminds: Bool { [.unverified, .triggered, .ready].contains(self) }
}

public struct InvestmentCell: Equatable, Sendable {
    public enum State: String, Sendable {
        case meets, fails, unrecorded, undisclosed, incomparable, absent, withdrawn
        /// Whoever wrote the condition may not see the figure, so the condition can't be used to find it out.
        case restricted
        /// Recorded, but under a different scope or as a cumulative figure.
        case basis
    }
    public let period: String
    public let state: State
    public var observation = ""
    /// The version that last changed the figure itself.
    public var revision = 0
    public var recordRev = 0
    public var value: String?
}

public struct InvestmentEvaluation: Equatable, Sendable {
    public let outcome: InvestmentOutcome
    /// Oldest period first.
    public var window: [InvestmentCell] = []
    public var subjects: [String] = []
}

public struct InvestmentPeriod: Hashable, Comparable, Sendable {
    public let type: String
    let index: Int

    public init?(_ value: InvestmentValue?) {
        guard let value, let count = Self.sizes[value.text("type")],
              let year = value["year"]?.integer, let n = value["n"]?.integer else { return nil }
        type = value.text("type")
        index = year * count + n - 1
    }

    private init(type: String, index: Int) { self.type = type; self.index = index }

    private static let sizes = ["year": 1, "half": 2, "quarter": 4, "month": 12]
    var previous: Self { Self(type: type, index: index - 1) }
    var yearAgo: Self { Self(type: type, index: index - (Self.sizes[type] ?? 1)) }

    public var key: String {
        let count = Self.sizes[type] ?? 1
        let number = String(index % count + 1)
        let year = String(index / count)
        return switch type {
        case "half": year + "H" + number
        case "quarter": year + "Q" + number
        case "month": year + "-" + (number.count == 1 ? "0" : "") + number
        default: year
        }
    }

    public static func label(_ key: String) -> String {
        if let split = key.firstIndex(of: "Q") { return key[..<split] + " 年第 " + key[key.index(after: split)...] + " 季度" }
        if let split = key.firstIndex(of: "H") { return key[..<split] + (key.hasSuffix("1") ? " 上半年" : " 下半年") }
        if let split = key.firstIndex(of: "-") { return key[..<split] + " 年 " + String(Int(key[key.index(after: split)...]) ?? 0) + " 月" }
        return key + " 年"
    }

    public static func < (a: Self, b: Self) -> Bool { a.index < b.index }
}

extension InvestmentProject {
    public func links(evidence id: String) -> [InvestmentRecord] { current("link").filter { $0.text("evidence") == id } }

    public func links(to type: String, _ id: String) -> [InvestmentRecord] {
        current("link").filter { $0.data?["target"]?.text("type") == type && $0.data?["target"]?.text("id") == id }
    }

    public func evidence(for type: String, _ id: String) -> [(link: InvestmentRecord, evidence: InvestmentRecord)] {
        links(to: type, id).compactMap { link in record("evidence", link.text("evidence")).map { (link, $0) } }
    }

    /// The material, and for a report everything it was made from, through other reports too.
    /// Every version of a report record counts, also a deleted one. Otherwise editing the record would free the text.
    func origins(_ material: String) -> Set<String> {
        var found: Set<String> = [], waiting = [material]
        while let key = waiting.popLast() {
            guard found.insert(key).inserted else { continue }
            waiting += reportVersions.filter { $0.text("material") == key }.flatMap { $0.data?.strings("materials") ?? [] }
        }
        return found
    }

    /// Whether everyone in the project may see it: nothing it was made from is withdrawn or shown to some only.
    public func isOpenToAll(_ material: String) -> Bool {
        origins(material).allSatisfy { materials[$0].map { $0.available && ($0.viewers ?? []).isEmpty } == true }
    }

    /// False when withdrawn, or for a report made from something withdrawn.
    public func isReadable(_ material: String) -> Bool {
        origins(material).allSatisfy { materials[$0]?.available == true }
    }

    /// Confirmed by the person responsible, and for a count still backed by enough of the evidence that was confirmed.
    /// Later evidence doesn't replace what was lost. The person confirms again.
    public func isFulfilled(_ condition: InvestmentRecord) -> Bool {
        if let fulfilled = told?.fulfilled { return fulfilled.contains(condition.id) }
        guard condition.data?["met"]?.flag == true else { return false }
        guard condition.text("kind") == "count" else { return true }
        let confirmed = lastSeq("condition", condition.id, fields: ["met", "metReason", "kind", "rule"])
        return countedSubjects(condition, until: confirmed).count >= condition.data?["rule"]?["needed"]?.integer ?? .max
    }

    /// A figure that rests on a material this person may not see. Only the service can tell.
    /// Withdrawing a material leaves its figures: only its text goes, and the source stays named.
    public func isLocked(_ observation: InvestmentRecord) -> Bool {
        told?.locked.contains(observation.id) == true
    }

    /// What current evidence quotes from a material, by evidence. The rest of the text is not kept.
    public func excerpts(_ material: String, _ text: InvestmentText) -> [String: String] {
        var found: [String: String] = [:], room = InvestmentText.allPassages
        for item in current("evidence") where item.text("material") == material {
            guard let passage = text.passage(item.data?["position"] ?? .null), !passage.isEmpty,
                  passage.unicodeScalars.count <= room else { continue }
            found[item.id] = passage
            room -= passage.unicodeScalars.count
        }
        return found
    }

    /// Withdrawn reports made from this material that still keep passages. Those can repeat its words.
    public func keptReports(from material: String) -> [InvestmentMaterial] {
        materials.values.filter { $0.id != material && $0.excerpts?.isEmpty == false && origins($0.id).contains(material) }.sorted { $0.id < $1.id }
    }

    /// The passage that was kept when its material was withdrawn.
    public func excerpt(_ evidence: InvestmentRecord) -> String? {
        materials[evidence.text("material")]?.excerpts?[evidence.id]
    }

    /// How many current figures have no other source that can still be opened once this material is withdrawn.
    public func resting(on material: String) -> Int {
        current("observation").filter { item in
            let sources = Set(evidence(for: "observation", item.id).map { $0.evidence.text("material") }).filter(isReadable)
            return !sources.isEmpty && sources.allSatisfy { origins($0).contains(material) }
        }.count
    }

    /// False when any version of a finding rests on something withdrawn. Calling it an inference later doesn't free it.
    public func isShown(_ finding: InvestmentRecord) -> Bool {
        versions("finding", finding.id).allSatisfy { item in
            ([item.data?["material"]?.string].compactMap { $0 } + (item.data?.strings("materials") ?? [])).allSatisfy(isReadable)
        }
    }

    /// What counts for a condition. With `until`, only what was already so at that point in the project.
    public func countedSubjects(_ condition: InvestmentRecord, until: Int = .max) -> [String] {
        Set(evidence(for: "condition", condition.id).compactMap { link, item -> String? in
            guard until == .max || lastSeq("link", link.id, fields: ["evidence", "target", "relation"]) <= until
                && lastSeq("evidence", item.id, fields: ["material", "position", "subject", "verdict"]) <= until else { return nil }
            guard link.text("relation") == "supports", item.text("verdict") == "valid",
                  isReadable(item.text("material")) else { return nil }
            let subject = SparkText.nfc(SparkText.trimECMAScriptWhitespace(item.text("subject"))).lowercased()
            return subject.isEmpty ? nil : subject
        }).sorted { $0.unicodeScalars.lexicographicallyPrecedes($1.unicodeScalars) }
    }

    public func evaluate(_ condition: InvestmentRecord) -> InvestmentEvaluation {
        guard let data = condition.data, let rule = data["rule"] else { return .init(outcome: .manual) }
        if data.text("kind") == "count" {
            let subjects = countedSubjects(condition)
            return .init(outcome: subjects.count >= rule["needed"]?.integer ?? .max ? .ready : .counting, subjects: subjects)
        }
        guard let metric = record("metric", rule.text("metric"))?.data,
              let threshold = InvestmentSchema.decimal(rule.text("threshold")) else { return .init(outcome: .empty) }
        let kind = rule.text("period")
        let rows = current("observation").compactMap { item -> (period: InvestmentPeriod, item: InvestmentRecord)? in
            guard let value = item.data, value.text("metric") == rule.text("metric"), value.text("kind") == "actual",
                  value["confirmed"]?.flag == true, value["period"]?.text("type") == kind,
                  let period = InvestmentPeriod(value["period"]) else { return nil }
            return (period, item)
        }
        guard var cursor = rows.map(\.period).max() else { return .init(outcome: .empty) }
        var window: [InvestmentCell] = []
        for _ in 0..<(rule["periods"]?.integer ?? 1) {
            let here = rows.filter { $0.period == cursor }.map(\.item)
            let match = here.first { item in
                ["scope", "span"].allSatisfy { (item.data?[$0] ?? metric[$0]) == metric[$0] }
            }
            window.insert(cell(cursor.key, match, others: here, rule: rule, threshold: threshold, unseen: told?.unseen[condition.id] ?? []), at: 0)
            cursor = cursor.previous
        }
        // One period that clearly misses the threshold settles it, whatever else is unknown.
        let outcome: InvestmentOutcome = window.contains { $0.state == .fails } ? .untriggered
            : window.allSatisfy { $0.state == .meets } ? .triggered : .unverified
        return .init(outcome: outcome, window: window)
    }

    private func cell(_ period: String, _ match: InvestmentRecord?, others: [InvestmentRecord],
                      rule: InvestmentValue, threshold: Decimal, unseen: Set<String>) -> InvestmentCell {
        guard let item = match ?? others.first else { return .init(period: period, state: .unrecorded) }
        let state: InvestmentCell.State
        if match == nil { state = .basis }
        else if unseen.contains(item.id) { state = .restricted }
        else if isLocked(item) { state = .withdrawn }
        else if let missing = item.data?["missing"]?.string { state = .init(rawValue: missing) ?? .absent }
        else if let value = InvestmentSchema.decimal(item.text("value")) {
            let ok = switch rule.text("op") {
            case "lt": value < threshold
            case "le": value <= threshold
            case "gt": value > threshold
            default: value >= threshold
            }
            state = ok ? .meets : .fails
        } else { state = .absent }
        return .init(period: period, state: state, observation: item.id,
                     revision: lastChange("observation", item.id, fields: Self.valueFields), recordRev: item.rev,
                     value: [.withdrawn, .restricted].contains(state) ? nil : item.data?["value"]?.string)
    }

    // MARK: Independent sources

    /// Groups evidence that goes back to the same publication. A group chosen by hand wins.
    public func sources(_ evidence: [InvestmentRecord]) -> [[InvestmentRecord]] {
        var parent = Array(evidence.indices)
        func root(_ i: Int) -> Int { parent[i] == i ? i : root(parent[i]) }
        var owners: [String: Int] = [:]
        for (index, item) in evidence.enumerated() {
            for key in sourceKeys(item) {
                if let other = owners[key] { parent[root(index)] = root(other) } else { owners[key] = index }
            }
        }
        var groups: [Int: [InvestmentRecord]] = [:]
        var order: [Int] = []
        for (index, item) in evidence.enumerated() {
            let key = root(index)
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(item)
        }
        return order.compactMap { groups[$0] }
    }

    private func sourceKeys(_ evidence: InvestmentRecord) -> [String] {
        var keys = evidence.data?["origin"]?.string.map { ["origin:" + $0] } ?? []
        guard let material = materials[evidence.text("material")] else { return keys.isEmpty ? ["evidence:" + evidence.id] : keys }
        keys.append("digest:" + material.digest)
        if !material.resource.isEmpty { keys.append("resource:" + material.resource) }
        let link = Self.canonicalLink(material.origin)
        if !link.isEmpty { keys.append("link:" + link) }
        return keys
    }

    /// Drops what varies between copies of one link: scheme, case of the host, fragment and tracking tags.
    public static func canonicalLink(_ raw: String) -> String {
        let text = SparkText.trimECMAScriptWhitespace(raw)
        guard let mark = text.range(of: "://"), ["http", "https"].contains(text[..<mark.lowerBound].lowercased()) else { return "" }
        let rest = text[mark.upperBound...].prefix { $0 != "#" }
        let address = rest.prefix { $0 != "?" }
        let query = rest.dropFirst(address.count + 1).split(separator: "&").filter { !$0.lowercased().hasPrefix("utm_") }
        let host = address.prefix { $0 != "/" }
        var path = String(address.dropFirst(host.count))
        while path.hasSuffix("/") { path.removeLast() }
        guard !host.isEmpty else { return "" }
        return host.lowercased() + path + (query.isEmpty ? "" : "?" + query.joined(separator: "&"))
    }

    // MARK: Looking back

    /// The last resolution of a project that ended in a no or not yet.
    public struct Passed: Equatable, Sendable {
        public let decision: InvestmentRecord
        /// The last look back.
        public let outcome: InvestmentRecord?
        /// The day of the next look back, empty when none is set.
        public let next: String
    }

    /// Decisions that were looked back on. An outcome can set another day, which ends when the next one is written.
    /// Correcting a decision isn't looking back on it.
    private var settled: Set<String> {
        var found: Set<String> = [], latest: [String: String] = [:]
        for item in current("decision") where item.text("kind") == "outcome" {
            let about = item.text("about")
            found.insert(about)
            if let earlier = latest.updateValue(item.id, forKey: about) { found.insert(earlier) }
        }
        return found
    }

    public var passed: Passed? {
        let decisions = current("decision")
        // Older resolutions may be entered after newer ones.
        func order(_ item: InvestmentRecord) -> (String, Int) {
            let date = item.text("date")
            return (date.isEmpty ? InvestmentClock.day(item.at, in: info.zone) : date, item.seq)
        }
        guard let last = decisions.filter({ $0.text("kind") == "resolution" }).max(by: { order($0) < order($1) }), ["rejected", "deferred"].contains(last.text("conclusion")) else { return nil }
        let outcome = decisions.last { $0.text("kind") == "outcome" && $0.text("about") == last.id }
        return Passed(decision: last, outcome: outcome, next: (outcome ?? last).text("nextReview"))
    }

    // MARK: Money

    /// Totals of one currency by how certain the money is. Never converted into another.
    public struct Funding: Equatable, Identifiable, Sendable {
        public let currency: String
        public var planned: Decimal = 0, reserved: Decimal = 0, committed: Decimal = 0, paid: Decimal = 0
        public var id: String { currency }

        public init(currency: String, planned: Decimal = 0, reserved: Decimal = 0, committed: Decimal = 0, paid: Decimal = 0) {
            (self.currency, self.planned, self.reserved, self.committed, self.paid) = (currency, planned, reserved, committed, paid)
        }
    }

    /// What was cancelled counts nowhere.
    public var funding: [Funding] {
        var totals: [String: Funding] = [:]
        for item in current("tranche") {
            let currency = item.text("currency"), amount = InvestmentSchema.decimal(item.text("amount")) ?? 0
            var row = totals[currency] ?? Funding(currency: currency)
            switch item.text("status") {
            case "planned": row.planned += amount
            case "reserved": row.reserved += amount
            case "committed": row.committed += amount
            case "paid": row.paid += amount
            default: continue
            }
            totals[currency] = row
        }
        return totals.values.sorted { $0.currency < $1.currency }
    }

    /// The day the last condition was confirmed, when that happened after the tranche was last written.
    public func ready(_ tranche: InvestmentRecord) -> String? {
        let found = (tranche.data?.strings("conditions") ?? []).compactMap { record("condition", $0) }
        guard let last = found.max(by: { $0.seq < $1.seq }), found.allSatisfy({ $0.data?["met"]?.flag == true }), last.seq > tranche.seq else { return nil }
        return InvestmentClock.day(last.at, in: info.zone)
    }

    /// Conditions of a tranche that nobody has confirmed yet, or that lost their evidence.
    public func unmet(_ data: InvestmentValue) -> [InvestmentRecord] {
        data.strings("conditions").compactMap { record("condition", $0) }.filter { !isFulfilled($0) }
    }

    private static let paidFields = ["amount", "currency", "status", "paidOn"]

    /// Records money and moves none. Whoever pays before the conditions are met says why.
    func verifyTranche(_ record: InvestmentRecord, old: InvestmentValue?, _ data: InvestmentValue) throws {
        guard info.enterprise else { throw InvestmentSchema.bad("type") }
        // A condition of another purpose, once met, speaks against the plan.
        for id in Set(data.strings("conditions")).subtracting(old?.strings("conditions") ?? [])
            where self.record("condition", id)?.text("purpose") != "prerequisite" { throw InvestmentSchema.bad("conditions") }
        let paid = old?.text("status") == "paid"
        if paid, data["correction"] == nil, Self.paidFields.contains(where: { old?[$0] != data[$0] }) {
            throw InvestmentProblem(400, "correction_required", field: "correction")
        }
        guard data.text("status") == "paid" else { return }
        guard data.text("paidOn") <= InvestmentClock.day(record.at, in: info.zone) else { throw InvestmentSchema.bad("paidOn") }
        if data["override"] != nil || paid && old?["conditions"] == data["conditions"] { return }
        let unmet = unmet(data)
        guard unmet.isEmpty else { throw InvestmentProblem(409, "conditions_open", field: "override", records: unmet.map(\.key)) }
    }

    // MARK: Due items

    public struct Due: Equatable, Identifiable, Sendable {
        public let record: InvestmentRecord
        public let date: String
        public var id: String { "due:" + record.key + ":" + date }
    }

    /// Computed when the project is read, so a computer that was off misses nothing.
    /// `viewer` is the person asking, who may still owe an opinion.
    public func due(on day: String, viewer: String) -> [Due] {
        guard !info.archived else { return [] }
        var result: [Due] = []
        func add(_ record: InvestmentRecord, _ field: String) {
            if let date = record.data?[field]?.string, date <= day { result.append(Due(record: record, date: date)) }
        }
        for item in current("thesis") where !["refuted", "retired"].contains(item.text("status")) { add(item, "nextReview") }
        for item in current("task") where item.text("state") == "open" { add(item, "due") }
        for item in current("event") where ["expected", "confirmed", "postponed"].contains(item.text("status")) { add(item, "date") }
        for item in current("promise") where ["open", "revised"].contains(item.text("status")) { add(item, "due") }
        for item in current("variance") { add(item, "due") }
        // An opinion is asked for from the first day on, not only on the last.
        for item in current("round") where item.data?["cancelled"] == nil && item.text("due") >= day {
            if item.data?["reviewers"]?.array.contains(where: { $0.text("member") == viewer }) == true,
               !submitted(item.id).contains(where: { $0.author == viewer }) { result.append(Due(record: item, date: item.text("due"))) }
        }
        for item in current("tranche") where Self.expected.contains(item.text("status")) {
            if let ready = ready(item), item.data?["due"]?.string ?? "9999" > day { result.append(Due(record: item, date: ready)) } else { add(item, "due") }
        }
        let settled = settled
        for item in current("decision") where !settled.contains(item.id) { add(item, "nextReview") }
        return result.sorted { ($0.date, $0.id) < ($1.date, $1.id) }
    }

    /// Money that was not paid yet.
    private static let expected = ["planned", "reserved", "committed"]

    public func upcoming(after day: String) -> [Due] {
        var result = current("event").filter { ["expected", "confirmed", "postponed"].contains($0.text("status")) }
            .compactMap { item in item.data?["date"]?.string.map { Due(record: item, date: $0) } }
        result += current("thesis").filter { !["refuted", "retired"].contains($0.text("status")) }
            .compactMap { item in item.data?["nextReview"]?.string.map { Due(record: item, date: $0) } }
        result += current("task").filter { $0.text("state") == "open" }
            .compactMap { item in item.data?["due"]?.string.map { Due(record: item, date: $0) } }
        result += (current("promise").filter { ["open", "revised"].contains($0.text("status")) } + current("variance"))
            .compactMap { item in item.data?["due"]?.string.map { Due(record: item, date: $0) } }
        result += current("tranche").filter { Self.expected.contains($0.text("status")) }
            .compactMap { item in item.data?["due"]?.string.map { Due(record: item, date: $0) } }
        return result.filter { $0.date > day }.sorted { ($0.date, $0.id) < ($1.date, $1.id) }
    }

    /// The strictest permission among the materials decides. A report is no freer than what it was made from.
    public func processing(_ ids: [String]) -> InvestmentMaterial.Processing {
        let levels = ids.flatMap(origins).map { id in
            guard isReadable(id), let item = materials[id], !InvestmentSources.isClosed(item.origin) else { return InvestmentMaterial.Processing.none }
            return item.model
        }
        return levels.contains(.none) ? .none : levels.contains(.local) ? .local : levels.isEmpty ? .none : .external
    }
}
