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
    }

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
            }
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
            if data.text("conclusion") == "diligence" { try need(!data.strings("tasks").isEmpty, "tasks") }
        default: break
        }
    }

    static let source = #"""
    {
      "version": 1,
      "objects": {
        "period": {"type": "enum:year|half|quarter|month", "year": "int:1900:2200", "n": "int:1:12", "end": "date"},
        "subject": {"name": "line:120", "market": "line:40?", "code": "line:40?", "class": "line:40?", "currency": "line:3?"},
        "target": {"type": "enum:thesis|condition|observation|option|task", "id": "id"},
        "position": {"section": "enum:body|summary?", "paragraph": "int:0:1000000?", "through": "int:0:1000000?", "page": "int:1:100000?", "ms": "int:0:1000000000?", "start": "int:0:2000000?", "end": "int:0:2000000?"},
        "rule": {"metric": "ref:metric?", "op": "enum:lt|le|gt|ge?", "threshold": "decimal?", "periods": "int:1:12?", "period": "enum:year|half|quarter|month?", "needed": "int:1:100?", "unit": "line:40?"},
        "proposal": {"type": "enum:thesis|observation|link", "statement": "text:2000?", "metric": "ref:metric?", "period": "object:period?", "value": "decimal?", "relation": "enum:supports|opposes|context?"}
      },
      "project": {
        "name": "line:120",
        "topic": "line:40?",
        "question": "text:1000?",
        "subjects": "objects:subject:20?",
        "cycle": "enum:weekly|monthly|quarterly|semiannual|yearly?",
        "start": "date?",
        "timezone": "zone"
      },
      "types": {
        "thesis": {"statement": "text:2000", "status": "enum:pending|partial|supported|challenged|refuted|retired", "owner": "member", "due": "date?", "nextReview": "date?", "conditions": "refs:condition?", "reason": "text:2000?", "signal": "ref:signal?"},
        "condition": {"text": "text:1000", "kind": "enum:metric|count|manual", "purpose": "enum:refute|review|prerequisite", "rule": "object:rule?", "owner": "member", "blocking": "bool?", "met": "bool?", "metReason": "text:2000?"},
        "metric": {"name": "line:120", "unit": "line:40", "currency": "line:3?", "scope": "enum:consolidated|parent|segment|entity", "span": "enum:single|cumulative|instant", "note": "text:2000?"},
        "observation": {"metric": "ref:metric", "period": "object:period", "kind": "enum:actual|forecast|scenario", "value": "decimal?", "missing": "enum:undisclosed|incomparable|absent?", "confirmed": "bool", "scope": "enum:consolidated|parent|segment|entity?", "span": "enum:single|cumulative|instant?", "scenario": "line:120?", "correction": "text:2000?", "note": "text:2000?"},
        "evidence": {"material": "material", "position": "object:position", "nature": "enum:disclosed|party|third|computed|inferred", "subject": "line:120?", "verdict": "enum:valid|insufficient?", "period": "object:period?", "published": "date?", "origin": "line:120?", "note": "text:2000?"},
        "link": {"evidence": "ref:evidence", "target": "object:target", "relation": "enum:supports|opposes|context", "note": "text:2000?"},
        "option": {"name": "line:120", "baseline": "bool?", "investment": "text:2000?", "funding": "text:2000?", "timing": "text:2000?", "benefits": "text:4000?", "risks": "text:4000?", "exit": "text:2000?"},
        "task": {"question": "text:2000", "evidence": "text:2000?", "owner": "member", "due": "date?", "blocking": "bool", "state": "enum:open|closed", "closing": "text:2000?"},
        "event": {"title": "line:200", "date": "date", "timezone": "zone?", "status": "enum:expected|confirmed|postponed|cancelled|occurred", "note": "text:2000?"},
        "decision": {"kind": "enum:diary|resolution|correction|outcome", "action": "enum:follow|buy|add|reduce|sell|hold?", "conclusion": "enum:approved|conditional|diligence|deferred|rejected?", "about": "ref:decision?", "reason": "text:8000", "dissent": "text:8000?", "conditions": "refs:condition?", "tasks": "refs:task?", "nextReview": "date?", "external": "line:200?", "date": "date?", "signal": "ref:signal?"},
        "signal": {},
        "suggestion": {"proposal": "object:proposal", "target": "object:target?", "material": "material", "position": "object:position", "model": "line:120", "cost": "line:40?", "state": "enum:pending|accepted|modified|dismissed"},
        "report": {"title": "line:200", "path": "line:1000?", "document": "line:128?", "material": "material?", "materials": "materials", "asOf": "date"}
      }
    }
    """#
}
