import Foundation

/// Field rules for research records. `contracts/schemas/investment/records.json` is the source,
/// and a test keeps this copy identical to it.
public enum InvestmentSchema {
    public struct References: Equatable, Sendable {
        public var records: [String] = []
        public var materials: [String] = []
        public var members: [String] = []
    }

    static let table: InvestmentValue = {
        do { return try JSONDecoder().decode(InvestmentValue.self, from: Data(source.utf8)) }
        catch { preconditionFailure("The bundled investment schema is not valid JSON: \(error)") }
    }()

    public static let recordTypes = Set((table["types"]?.fields ?? [:]).keys)

    /// A reviewer who was asked to argue against the proposal. Counted apart from the others.
    public static let challenger = "challenger"
    /// Kept as first written, together with what was known then.
    public static let finalTypes: Set = ["decision", "preview", "memo"]

    /// A stored record without what the program added. Only this can be sent back.
    public static func sent(_ data: InvestmentValue) -> InvestmentValue { data.setting("snapshot", nil).setting("result", nil) }

    /// Values a field accepts, in the order the contract lists them.
    public static func choices(_ type: String, _ field: String) -> [String] {
        let rule = (table["types"]?[type] ?? table["objects"]?[type])?.text(field) ?? ""
        guard rule.hasPrefix("enum:") else { return [] }
        return rule.dropFirst(5).split(separator: "|").map { $0.hasSuffix("?") ? String($0.dropLast()) : String($0) }
    }

    static func bad(_ field: String) -> InvestmentProblem { InvestmentProblem(400, "invalid_request", field: field) }

    public static func isID(_ text: String) -> Bool {
        (1...64).contains(text.utf8.count) && text.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }

    public static func isDate(_ text: String) -> Bool {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              text.utf8.allSatisfy({ (48...57).contains($0) || $0 == 45 }),
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              year >= 1, (1...12).contains(month) else { return false }
        let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
        let days = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        return (1...days[month - 1]).contains(day)
    }

    /// Money and ratios stay decimal strings. Binary floating point never touches them.
    public static func decimal(_ text: String) -> Decimal? {
        var digits = text[...]
        if digits.first == "-" { digits = digits.dropFirst() }
        let parts = digits.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count),
              parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }),
              parts[0].count <= 24, parts[0].count == 1 || parts[0].first != "0",
              parts.count == 1 || parts[1].count <= 12 else { return nil }
        return Decimal(string: text, locale: Locale(identifier: "en_US_POSIX"))
    }

    public static func validProject(_ data: InvestmentValue) throws {
        var found = References()
        try check(data, against: table["project"]?.fields ?? [:], path: "", into: &found)
        let known = subjectIDs(data)
        guard Set(known).count == known.count else { throw bad("subjects.id") }
    }

    /// Metrics and outlooks name a subject by this, so a new name loses nothing. Older projects have none yet.
    public static func subjectIDs(_ project: InvestmentValue) -> [String] { (project["subjects"]?.array ?? []).compactMap { $0["id"]?.string } }

    @discardableResult
    public static func validate(_ type: String, _ data: InvestmentValue) throws -> References {
        guard let spec = table["types"]?[type]?.fields else { throw bad("type") }
        var found = References()
        try check(data, against: spec, path: "", into: &found)
        try relations(type, data)
        return found
    }

    private static func check(_ data: InvestmentValue, against spec: [String: InvestmentValue], path: String,
                              into found: inout References) throws {
        guard case .object(let fields) = data else { throw bad(path) }
        if let extra = fields.keys.sorted().first(where: { spec[$0] == nil }) { throw bad(path + extra) }
        for (key, rule) in spec.sorted(by: { $0.key < $1.key }) {
            var rule = rule.string ?? ""
            let optional = rule.hasSuffix("?")
            if optional { rule.removeLast() }
            guard let value = fields[key] else {
                if optional { continue }
                throw bad(path + key)
            }
            try check(value, rule: rule, path: path + key, into: &found)
        }
    }

    private static func check(_ value: InvestmentValue, rule: String, path: String, into found: inout References) throws {
        let parts = rule.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        let ok: Bool
        switch parts[0] {
        case "text", "line":
            let text = value.string ?? ""
            ok = SparkText.hasVisibleText(text) && text.unicodeScalars.count <= Int(parts[1]) ?? 0
                && !text.contains("\0") && (parts[0] == "text" || !text.unicodeScalars.contains { $0 == "\n" || $0 == "\r" })
        case "enum": ok = value.string.map { parts[1].split(separator: "|").map(String.init).contains($0) } ?? false
        case "date": ok = value.string.map(isDate) ?? false
        case "decimal": ok = value.string.flatMap(decimal) != nil
        case "int": ok = value.integer.map { ((Int(parts[1]) ?? 0)...(Int(parts[2]) ?? 0)).contains($0) } ?? false
        case "bool": ok = value.flag != nil
        case "zone": ok = value.string.map { ($0 == "UTC" || $0.contains("/")) && TimeZone(identifier: $0) != nil } ?? false
        case "id": ok = value.string.map(isID) ?? false
        case "member", "material", "ref":
            guard let id = value.string, (1...128).contains(id.utf8.count) else { throw bad(path) }
            if parts[0] == "member" { found.members.append(id) }
            else if parts[0] == "material" { found.materials.append(id) }
            else { found.records.append(parts[1] + ":" + id) }
            ok = true
        case "refs", "materials":
            guard case .list(let items) = value, items.count <= 200 else { throw bad(path) }
            let ids = items.compactMap(\.string)
            guard ids.count == items.count, Set(ids).count == ids.count else { throw bad(path) }
            if parts[0] == "materials" { found.materials += ids }
            else { found.records += ids.map { parts[1] + ":" + $0 } }
            ok = true
        case "object":
            try check(value, against: table["objects"]?[parts[1]]?.fields ?? [:], path: path + ".", into: &found)
            try relations(parts[1], value, path: path + ".")
            if parts[1] == "target" { found.records.append(value.text("type") + ":" + value.text("id")) }
            ok = true
        case "objects":
            guard case .list(let items) = value, items.count <= Int(parts[2]) ?? 0 else { throw bad(path) }
            for item in items {
                try check(item, against: table["objects"]?[parts[1]]?.fields ?? [:], path: path + ".", into: &found)
                try relations(parts[1], item, path: path + ".")
            }
            ok = true
        case "decimals":
            ok = (1...(Int(parts[1]) ?? 1)).contains(value.array.count) && value.array.allSatisfy { $0.string.flatMap(decimal) != nil }
        case "lines":
            guard case .list(let items) = value, items.count <= Int(parts[1]) ?? 0 else { throw bad(path) }
            for item in items { try check(item, rule: "line:" + parts[2], path: path, into: &found) }
            ok = true
        default: ok = false
        }
        guard ok else { throw bad(path) }
    }

    /// Rules that involve more than one field.
    private static func relations(_ type: String, _ data: InvestmentValue, path: String = "") throws {
        func need(_ ok: Bool, _ field: String) throws { guard ok else { throw bad(path + field) } }
        switch type {
        case "period":
            let limit = ["year": 1, "half": 2, "quarter": 4, "month": 12][data.text("type")] ?? 0
            try need((data["n"]?.integer ?? 0) <= limit, "n")
        case "position":
            let kinds = ["section", "page", "ms"].filter { data[$0] != nil }
            try need(kinds.count == 1 || kinds == ["section", "ms"], "section")
            try need((data["section"] == nil) == (data["paragraph"] == nil), "paragraph")
            if let last = data["through"]?.integer { try need(last >= data["paragraph"]?.integer ?? .max, "through") }
            try need((data["start"] == nil) == (data["end"] == nil), "end")
            if let start = data["start"]?.integer, let end = data["end"]?.integer {
                try need(start < end && data["through"] == nil, "end")
            }
        case "condition":
            let rule = Set(data["rule"]?.fields.keys.map { $0 } ?? [])
            switch data.text("kind") {
            case "metric": try need(rule == ["metric", "op", "threshold", "periods", "period"], "rule")
            case "count": try need(rule == ["needed"] || rule == ["needed", "unit"], "rule")
            default: try need(data["rule"] == nil, "rule")
            }
            if data["met"]?.flag == true { try need(data["metReason"] != nil, "metReason") }
        case "observation":
            try need((data["value"] == nil) != (data["missing"] == nil), "value")
            try need((data.text("kind") == "scenario") == (data["scenario"] != nil), "scenario")
        case "task":
            try need(data.text("state") == "open" || data["closing"] != nil, "closing")
        case "decision":
            let kind = data.text("kind")
            try need((kind == "diary") == (data["action"] != nil), "action")
            try need((kind == "resolution") == (data["conclusion"] != nil), "conclusion")
            try need(["correction", "outcome"].contains(kind) == (data["about"] != nil), "about")
            for field in ["cause", "lesson"] { try need(kind == "outcome" || data[field] == nil, field) }
            try need(kind == "resolution" || data["memo"] == nil, "memo")
            if data.text("conclusion") == "diligence" { try need(!data.strings("tasks").isEmpty, "tasks") }
            for field in ["proposer", "owner", "renews"] { try need(kind == "resolution" || data[field] == nil, field) }
            // Whoever renews a decision says what they would do without the earlier one.
            try need((data["renews"] != nil) == (data["afresh"] != nil), "afresh")
            for field in ["stands", "process"] { try need(kind == "outcome" || data[field] == nil, field) }
        case "expectation":
            if let low = decimal(data.text("low")), let high = decimal(data.text("high")) { try need(low <= high, "high") }
        case "preview":
            let metrics = (data["items"]?.array ?? []).map { $0.text("metric") }
            try need(!metrics.isEmpty && Set(metrics).count == metrics.count, "items")
        case "input":
            let key = data.text("key"), flow = InvestmentAnalysis.flowNumber(key) != nil
            try need(flow || ["rate", "growth", "base", "debt", "shares", "multiple", "scale"].contains(key), "key")
            try need(data["value"] == nil || data["observation"] == nil, "value")
            try need(data["observation"] == nil || flow || ["base", "debt", "shares"].contains(key), "observation")
            if let value = decimal(data.text("value")) { try need(isInRange(key, value), "value") }
        case "calculation": try calculation(data, path: path)
        case "peer": try need(decimal(data.text("multiple")) ?? 0 > 0, "multiple")
        case "tranche":
            // Small enough that every client adds it up exactly.
            let amount = decimal(data.text("amount")) ?? 0, places = data.text("amount").split(separator: ".").dropFirst().first?.count ?? 0
            try need(amount > 0 && amount < 1_000_000_000_000_000 && places <= 4, "amount")
            try need(data.text("currency").utf8.count == 3 && data.text("currency").utf8.allSatisfy { (65...90).contains($0) }, "currency")
            try need((data.text("status") == "paid") == (data["paidOn"] != nil), "paidOn")
            try need(data.text("status") == "paid" || data["override"] == nil, "override")
        case "limits": try need(isNotNegative(data, "cost"), "cost")
        case "step":
            let kind = data.text("kind")
            try need((kind == "materials") == !data.strings("materials").isEmpty, "materials")
            try need((kind == "materials") == (data["query"] == nil), "query")
            if let query = data["query"]?.string { try need(isQuery(kind, query), "query") }
        case "investigation":
            let steps = data["steps"]?.array ?? []
            try need(Set(steps.map { $0.text("key") }).count == steps.count && (!steps.isEmpty || data.text("state") == "draft"), "steps")
            try need(isNotNegative(data, "cost"), "cost")
            let rounds = data["limits"]?["rounds"]?.integer ?? 0
            try need(steps.allSatisfy { $0["round"]?.integer ?? .max <= rounds }, "steps")
        case "finding":
            try need((data["material"] == nil) == (data["position"] == nil), "position")
            // A stated fact without a passage behind it is only a claim.
            try need(!["fact", "counter"].contains(data.text("kind")) || data["material"] != nil, "material")
        case "round":
            let members = (data["reviewers"]?.array ?? []).map { $0.text("member") }
            try need(!members.isEmpty && Set(members).count == members.count, "reviewers")
            // Somebody has to say what they think themselves.
            try need((data["reviewers"]?.array ?? []).contains { $0.text("role") != challenger }, "reviewers")
        case "point": try need((data["material"] == nil) == (data["position"] == nil), "position")
        case "opinion": try opinion(data, path: path)
        default: break
        }
    }

    private static func opinion(_ data: InvestmentValue, path: String) throws {
        func need(_ ok: Bool, _ field: String) throws { guard ok else { throw bad(path + field) } }
        let reply = data["to"] != nil, model = data["model"] != nil, submitted = data.text("state") == "submitted"
        let points = data["points"]?.array ?? [], materials = data.strings("materials")
        try need(reply == (data["point"] != nil), "point")
        try need(reply == (data["reply"] != nil), "reply")
        try need(reply != (data["role"] != nil), "role")
        try need(!reply || data["stance"] == nil, "stance")
        try need(!reply || submitted, "state")
        // Only a model quotes materials directly. People cite evidence, which others can check and dispute.
        try need(!(model && reply), "model")
        try need(model == !materials.isEmpty, "materials")
        try need(model || data["cost"] == nil, "cost")
        // Objections somebody was asked to look for aren't their own conclusion, and a model needs no such duty.
        let objects = data.text("role") == challenger
        try need(!(objects && model), "role")
        try need(!(objects && data["stance"] != nil), "stance")
        try need(points.allSatisfy { $0["material"] == nil || materials.contains($0.text("material")) }, "points")
        try need(!model || submitted, "state")
        if reply { try need(points.count == 1 && !points[0].strings("evidence").isEmpty, "points") }
        else if submitted {
            try need(objects || data["stance"] != nil, "stance")
            try need(!points.isEmpty, "points")
        }
    }

    private static func isNotNegative(_ data: InvestmentValue, _ field: String) -> Bool { decimal(data.text(field)) ?? -1 >= 0 }

    /// Only public addresses of the one connected source. The part after # names the kind of report and isn't sent.
    public static func isQuery(_ kind: String, _ text: String) -> Bool {
        guard text.utf8.allSatisfy({ $0 < 128 }) else { return false }
        return switch kind {
        case "facts": text.wholeMatch(of: /https:\/\/data\.sec\.gov\/api\/xbrl\/companyconcept\/CIK[0-9]{10}\/[a-z\-]{2,20}\/[A-Za-z0-9]{1,200}\.json/) != nil
        case "filing": text.wholeMatch(of: /https:\/\/data\.sec\.gov\/submissions\/CIK[0-9]{10}\.json#[0-9A-Z\-]{1,10}/) != nil
        default: false
        }
    }

    /// Outside these the discount factors stop being meaningful.
    static func isInRange(_ key: String, _ value: Decimal) -> Bool {
        switch key {
        case "rate", "growth": value >= -90 && value <= 1000
        case "scale": value >= 0 && value <= 1000
        case "multiple": value > 0
        default: true
        }
    }

    /// The inputs a method takes besides cash flows.
    public static func inputs(method: String, terminal: String) -> [String] {
        let own = ["cashflow": ["rate", "scale"], "dcf": ["rate", "scale", "debt", "shares"], "multiple": ["base", "debt", "shares"]]
        let end = ["growth": ["growth"], "multiple": ["base", "multiple"]]
        return (own[method] ?? []) + (end[terminal] ?? [])
    }

    private static func calculation(_ data: InvestmentValue, path: String) throws {
        func need(_ ok: Bool, _ field: String) throws { guard ok else { throw bad(path + field) } }
        let method = data.text("method")
        let allowed = inputs(method: method, terminal: data.text("terminal"))
        func fits(_ key: String) -> Bool {
            if allowed.contains(key) { return true }
            guard let number = InvestmentAnalysis.flowNumber(key), method != "multiple" else { return false }
            return number >= (method == "dcf" ? 1 : 0)
        }
        try need(method == "dcf" || data["terminal"] == nil, "terminal")
        try need((method == "multiple") == (data["basis"] != nil), "basis")
        try need((method == "multiple") == !(data["peers"]?.array ?? []).isEmpty, "peers")
        let scenarios = data["scenarios"]?.array ?? []
        for (items, name) in [(data["inputs"]?.array ?? [], "inputs")] + scenarios.map({ ($0["changes"]?.array ?? [], "scenarios") }) {
            let keys = items.map { $0.text("key") }
            try need(Set(keys).count == keys.count && keys.allSatisfy(fits), name)
            // A scenario states what it changes. Leaving a value out there would hide the change.
            try need(name == "inputs" || !items.isEmpty && items.allSatisfy { $0["value"] != nil || $0["observation"] != nil }, name)
        }
        let names = scenarios.map { $0.text("name") }
        try need(Set(names).count == names.count && !names.contains(InvestmentAnalysis.baseName), "scenarios")
        if let table = data["sensitivity"] {
            // Varying what the valuation doesn't use would fill a table with one number.
            let given = Set((data["inputs"]?.array ?? []).filter { $0["value"] != nil || $0["observation"] != nil }.map { $0.text("key") } + ["scale"])
            try need(method != "multiple" && table.text("row") != table.text("column"), "sensitivity")
            for (axis, values) in [("row", "rows"), ("column", "columns")] {
                let key = table.text(axis)
                try need(fits(key) && given.contains(key) && table.strings(values).allSatisfy { decimal($0).map { isInRange(key, $0) } ?? false }, "sensitivity")
            }
        }
    }

    static let source = #"""
    {
      "version": 1,
      "objects": {
        "period": {"type": "enum:year|half|quarter|month", "year": "int:1900:2200", "n": "int:1:12", "end": "date"},
        "subject": {"id": "id?", "name": "line:120", "market": "line:40?", "code": "line:40?", "class": "line:40?", "currency": "line:3?", "cik": "line:10?", "standing": "enum:watch|focus|paused|excluded?"},
        "target": {"type": "enum:thesis|condition|observation|option|task|promise", "id": "id"},
        "position": {"section": "enum:body|summary?", "paragraph": "int:0:1000000?", "through": "int:0:1000000?", "page": "int:1:100000?", "ms": "int:0:1000000000?", "start": "int:0:2000000?", "end": "int:0:2000000?"},
        "rule": {"metric": "ref:metric?", "op": "enum:lt|le|gt|ge?", "threshold": "decimal?", "periods": "int:1:12?", "period": "enum:year|half|quarter|month?", "needed": "int:1:100?", "unit": "line:40?"},
        "proposal": {"type": "enum:thesis|observation|link|promise", "topic": "line:120?", "statement": "text:2000?", "metric": "ref:metric?", "period": "object:period?", "value": "decimal?", "relation": "enum:supports|opposes|context?"},
        "feed": {"provider": "enum:sec", "cik": "line:10?", "entity": "line:200", "tag": "line:200", "form": "line:20?", "accession": "line:40?", "filed": "date?", "retrieved": "int:0:9999999999"},
        "expectation": {"metric": "ref:metric", "low": "decimal?", "high": "decimal?", "guidance": "text:1000?", "expected": "decimal?", "question": "text:500?"},
        "input": {"key": "id", "value": "decimal?", "observation": "ref:observation?", "note": "line:200?"},
        "peer": {"name": "line:120", "multiple": "decimal", "note": "line:200?"},
        "scenario": {"name": "line:40", "changes": "objects:input:40"},
        "sensitivity": {"row": "id", "rows": "decimals:7", "column": "id", "columns": "decimals:7"},
        "limits": {"rounds": "int:1:3", "minutes": "int:1:240", "cost": "decimal"},
        "step": {"key": "id", "question": "text:500", "kind": "enum:materials|facts|filing", "materials": "materials?", "query": "line:400?", "round": "int:1:3", "state": "enum:pending|running|done|failed|skipped", "note": "text:1000?", "cost": "decimal?", "reserve": "decimal?"},
        "reviewer": {"member": "member", "role": "enum:industry|technology|customer|finance|strategy|risk|challenger"},
        "point": {"kind": "enum:reason|failure|indicator|mitigation|residual|question", "text": "text:2000", "evidence": "refs:evidence?", "material": "material?", "position": "object:position?"}
      },
      "project": {
        "name": "line:120",
        "topic": "line:40?",
        "question": "text:1000?",
        "subjects": "objects:subject:20?",
        "cycle": "enum:weekly|monthly|quarterly|semiannual|yearly?",
        "start": "date?",
        "timezone": "zone",
        "external": "bool?",
        "secrets": "lines:30:60?"
      },
      "types": {
        "thesis": {"statement": "text:2000", "status": "enum:pending|partial|supported|challenged|refuted|retired", "owner": "member", "due": "date?", "nextReview": "date?", "conditions": "refs:condition?", "reason": "text:2000?", "signal": "ref:signal?"},
        "condition": {"text": "text:1000", "kind": "enum:metric|count|manual", "purpose": "enum:refute|review|prerequisite", "rule": "object:rule?", "owner": "member", "blocking": "bool?", "met": "bool?", "metReason": "text:2000?"},
        "metric": {"name": "line:120", "unit": "line:40", "currency": "line:3?", "scope": "enum:consolidated|parent|segment|entity", "span": "enum:single|cumulative|instant", "subject": "id?", "note": "text:2000?"},
        "observation": {"metric": "ref:metric", "period": "object:period", "kind": "enum:actual|forecast|scenario", "value": "decimal?", "missing": "enum:undisclosed|incomparable|absent?", "confirmed": "bool", "scope": "enum:consolidated|parent|segment|entity?", "span": "enum:single|cumulative|instant?", "scenario": "line:120?", "correction": "text:2000?", "feed": "object:feed?", "note": "text:2000?"},
        "evidence": {"material": "material", "position": "object:position", "nature": "enum:disclosed|party|third|computed|inferred", "subject": "line:120?", "verdict": "enum:valid|insufficient?", "period": "object:period?", "published": "date?", "origin": "line:120?", "informant": "enum:customer|prospect|former|peer|expert|company?", "note": "text:2000?"},
        "link": {"evidence": "ref:evidence", "target": "object:target", "relation": "enum:supports|opposes|context", "note": "text:2000?"},
        "option": {"name": "line:120", "baseline": "bool?", "investment": "text:2000?", "funding": "text:2000?", "timing": "text:2000?", "benefits": "text:4000?", "risks": "text:4000?", "exit": "text:2000?"},
        "task": {"question": "text:2000", "evidence": "text:2000?", "owner": "member", "due": "date?", "blocking": "bool", "state": "enum:open|closed", "closing": "text:2000?"},
        "event": {"title": "line:200", "date": "date", "timezone": "zone?", "status": "enum:expected|confirmed|postponed|cancelled|occurred", "note": "text:2000?"},
        "decision": {"kind": "enum:diary|resolution|correction|outcome", "action": "enum:follow|buy|add|reduce|sell|hold|track|adjust|respond?", "conclusion": "enum:approved|conditional|diligence|deferred|rejected?", "about": "ref:decision?", "reason": "text:8000", "dissent": "text:8000?", "conditions": "refs:condition?", "tasks": "refs:task?", "nextReview": "date?", "external": "line:200?", "date": "date?", "signal": "ref:signal?", "memo": "ref:memo?", "cause": "enum:information|judgement|execution|external?", "lesson": "text:2000?", "stands": "enum:yes|partly|no?", "process": "enum:sound|flawed?", "proposer": "member?", "owner": "member?", "renews": "ref:decision?", "afresh": "text:4000?"},
        "signal": {},
        "suggestion": {"proposal": "object:proposal", "target": "object:target?", "material": "material", "position": "object:position", "model": "line:120", "cost": "line:40?", "state": "enum:pending|accepted|modified|dismissed"},
        "report": {"title": "line:200", "path": "line:1000?", "document": "line:128?", "material": "material?", "materials": "materials", "asOf": "date"},
        "preview": {"title": "line:200", "period": "object:period", "date": "date?", "items": "objects:expectation:30", "note": "text:2000?"},
        "promise": {"topic": "line:120", "statement": "text:2000", "speaker": "line:120?", "period": "object:period?", "due": "date?", "status": "enum:open|kept|missed|revised|dropped", "reason": "text:2000?"},
        "variance": {"metric": "ref:metric", "period": "object:period", "cause": "enum:information|judgement|execution|external", "reason": "text:2000", "owner": "member", "action": "text:2000?", "due": "date?"},
        "calculation": {"name": "line:120", "method": "enum:cashflow|dcf|multiple", "unit": "line:40", "currency": "line:3?", "year": "int:1900:2200?", "option": "ref:option?", "terminal": "enum:growth|multiple?", "basis": "enum:equity|enterprise?", "inputs": "objects:input:40", "peers": "objects:peer:20?", "scenarios": "objects:scenario:5?", "sensitivity": "object:sensitivity?", "note": "text:2000?"},
        "investigation": {"question": "text:1000", "state": "enum:draft|approved|running|paused|completed|stopped", "steps": "objects:step:12", "limits": "object:limits", "model": "line:200", "entity": "line:200?", "round": "int:1:3", "elapsed": "int:0:100000", "cost": "decimal", "device": "line:64?", "lease": "int:0:9999999999?", "reason": "text:1000?"},
        "finding": {"investigation": "ref:investigation", "step": "id", "kind": "enum:fact|inference|counter|unknown|next", "text": "text:2000", "material": "material?", "position": "object:position?", "materials": "materials?", "used": "bool?"},
        "round": {"question": "text:2000", "materials": "materials", "reviewers": "objects:reviewer:20", "due": "date", "timezone": "zone", "cancelled": "text:1000?"},
        "opinion": {"round": "ref:round", "state": "enum:draft|submitted", "role": "enum:industry|technology|customer|finance|strategy|risk|challenger?", "stance": "enum:support|conditional|oppose|undecided?", "points": "objects:point:20", "model": "line:120?", "materials": "materials?", "cost": "line:40?", "to": "ref:opinion?", "point": "int:0:19?", "reply": "enum:accept|partly|reject?"},
        "memo": {"title": "line:200", "request": "text:4000", "amount": "text:2000?", "option": "ref:option?", "strategy": "text:4000?", "worst": "text:4000?", "plan": "text:4000?", "summary": "text:4000?"},
        "outlook": {"title": "line:120", "subject": "id?", "option": "ref:option?", "strength": "text:2000?", "upside": "text:4000", "premises": "refs:thesis?", "downside": "text:4000", "calculation": "ref:calculation?", "note": "text:2000?"},
        "tranche": {"name": "line:120", "amount": "decimal", "currency": "line:3", "status": "enum:planned|reserved|committed|paid|cancelled", "due": "date?", "paidOn": "date?", "conditions": "refs:condition?", "override": "text:2000?", "correction": "text:2000?", "note": "text:2000?"}
      }
    }
    """#
}
