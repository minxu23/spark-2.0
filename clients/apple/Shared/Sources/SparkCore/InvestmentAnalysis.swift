import Foundation

/// Valuations. Mirrors packages/foundation/investment_analysis.py, and calculations.json holds the samples that both must
/// pass. Money and rates are decimals. Only the search for an internal rate of return uses binary floating point, and its
/// answer is rounded to 0.0001%.
public enum InvestmentAnalysis {
    /// Stored with every result. Raise it when a formula changes, so that older results are shown as such.
    public static let formula = 1
    public static let baseName = "基准"
    public static let lastPeriod = 30
    static let largest = Decimal(sign: .plus, exponent: 24, significand: 1)
    /// Division leaves a remainder far below this.
    private static let nothing = Decimal(sign: .plus, exponent: -9, significand: 1)
    /// A rate of return is looked for between -90% and 1000%.
    private static let low = 1.0 / 11, high = 10.0

    /// The period of a cash flow key such as `flow-3`.
    public static func flowNumber(_ key: String) -> Int? {
        guard key.hasPrefix("flow-") else { return nil }
        let digits = key.dropFirst(5)
        guard let number = Int(digits), String(number) == digits, (0...lastPeriod).contains(number) else { return nil }
        return number
    }

    /// At most `places` decimals, without trailing zeros.
    static func text(_ value: Decimal, places: Int = 6) -> String {
        var value = value, result = Decimal()
        NSDecimalRound(&result, &value, places, .bankers)
        var text = "\(result)"
        if text.contains(".") {
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
        }
        return text == "-0" ? "0" : text
    }

    /// `figure` returns a recorded figure, or why it can't be used. Missing input is named, never counted as zero.
    static func compute(_ data: InvestmentValue, figure: (String) -> Figure) -> InvestmentValue {
        let method = data.text("method")
        let base = resolve(data["inputs"]?.array ?? [], figure)
        var cases = [(name: baseName, inputs: base)]
        for scenario in data["scenarios"]?.array ?? [] {
            let changed = resolve(scenario["changes"]?.array ?? [], figure)
            cases.append((scenario.text("name"), base.merging(changed) { $1 }))
        }
        let results = cases.map { evaluate(data, $0.inputs) }
        var result: InvestmentValue = ["formula": .int(formula), "cases": .list(zip(cases, results).map { item, found in
            ["name": .text(item.name), "values": .object(found.values), "problems": .list(found.problems.map { .text($0) })]
        })]
        let order = ["cashflow": ["npv"], "dcf": ["perShare", "equity", "enterprise"]][method] ?? []
        guard let measure = order.first(where: { results[0].values[$0] != nil }) else { return result }
        result = result.setting("measure", .text(measure))
        if let table = data["sensitivity"] {
            result = result.setting("grid", .list(table.strings("rows").map { row in
                .list(table.strings("columns").map { column in
                    var inputs = base
                    inputs[table.text("row")] = InvestmentSchema.decimal(row).map { .value($0) }
                    inputs[table.text("column")] = InvestmentSchema.decimal(column).map { .value($0) }
                    return evaluate(data, inputs).values[measure] ?? ""
                })
            }))
        }
        return result
    }

    enum Figure: Equatable {
        case value(Decimal), problem(String)
    }

    private static func resolve(_ inputs: [InvestmentValue], _ figure: (String) -> Figure) -> [String: Figure] {
        var result: [String: Figure] = [:]
        for item in inputs {
            if let value = InvestmentSchema.decimal(item.text("value")) { result[item.text("key")] = .value(value) }
            else if let id = item["observation"]?.string { result[item.text("key")] = figure(id) }
        }
        return result
    }

    private static func evaluate(_ data: InvestmentValue, _ inputs: [String: Figure]) -> (values: [String: InvestmentValue], problems: [String]) {
        var run = Run(data: data, inputs: inputs)
        switch data.text("method") {
        case "cashflow": run.cashflow()
        case "dcf": run.discounted()
        default: run.compared()
        }
        return (run.values, run.problems)
    }

    /// One case of one valuation.
    private struct Run {
        let data: InvestmentValue
        let inputs: [String: Figure]
        var values: [String: InvestmentValue] = [:]
        var problems: [String] = []
        private var oversized: [String] = []

        init(data: InvestmentValue, inputs: [String: Figure]) {
            self.data = data
            self.inputs = inputs
        }

        private func known(_ key: String) -> Decimal? {
            if case .value(let value) = inputs[key] { value } else { nil }
        }

        private mutating func take(_ key: String) -> Decimal? {
            if let value = known(key) { return value }
            if case .problem(let reason) = inputs[key] { problems.append(reason + ":" + key) } else { problems.append("missing:" + key) }
            return nil
        }

        private mutating func set(_ key: String, _ value: Decimal) {
            if abs(value) >= largest { oversized.append("too_large:" + key) } else { values[key] = .text(text(value)) }
        }

        /// Every period up to the last one that is named anywhere, so that a gap is noticed.
        private mutating func periods(from first: Int) -> [Decimal]? {
            let groups = [data["inputs"]?.array ?? []] + (data["scenarios"]?.array ?? []).map { $0["changes"]?.array ?? [] }
            let last = groups.joined().compactMap { flowNumber($0.text("key")) }.max() ?? first
            var flows: [Decimal] = []
            for number in first...max(first, last) { if let flow = take("flow-\(number)") { flows.append(flow) } }
            guard flows.count == max(first, last) - first + 1 else { return nil }
            let scale = (known("scale") ?? 100) / 100
            return flows.enumerated().map { $0 + first == 0 ? $1 : $1 * scale }
        }

        private func factors(_ rate: Decimal, _ count: Int) -> [Decimal] {
            var result = [Decimal(1)]
            for _ in 0..<count { result.append(result[result.count - 1] / (1 + rate / 100)) }
            return result
        }

        mutating func cashflow() {
            let flows = periods(from: 0), rate = take("rate")
            defer { problems += oversized }
            guard let flows else { return }
            let present = rate.map { zip(flows, factors($0, flows.count - 1)).map(*) }
            if let present { set("npv", present.reduce(0, +)) }
            let signs = flows.filter { $0 != 0 }.map { $0 > 0 }
            if zip(signs, signs.dropFirst()).contains(where: { $0 != $1 }) {
                let rates = returns(flows)
                if rates.isEmpty { problems.append("irr_range") } else { values["irr"] = .list(rates.map { .text($0) }) }
                if rates.count > 1 { problems.append("irr_multiple") }
            } else {
                problems.append("irr_none")
            }
            for (key, series) in [("payback", flows), ("discountedPayback", present)] {
                guard let series else { continue }
                if let value = payback(series) { set(key, value) } else { problems.append("not_recovered:" + key) }
            }
        }

        mutating func discounted() {
            let flows = periods(from: 1), rate = take("rate"), terminal = data.text("terminal")
            defer { problems += oversized }
            let growth = terminal == "growth" ? take("growth") : 0
            let base = terminal == "multiple" ? take("base") : 0
            let multiple = terminal == "multiple" ? take("multiple") : 0
            guard let flows, let rate, let growth, let base, let multiple else { return }
            let steps = factors(rate, flows.count)
            guard terminal != "growth" || growth < rate else { problems.append("growth_too_high"); return }
            let last = flows[flows.count - 1]
            guard terminal.isEmpty || (terminal == "multiple" ? base : last) > 0 else { problems.append("terminal_not_positive"); return }
            let end: Decimal = switch terminal {
            case "growth": last * (1 + growth / 100) / ((rate - growth) / 100)
            case "multiple": base * multiple
            default: 0
            }
            let present = zip(flows, steps.dropFirst()).map(*).reduce(0, +), later = end * steps[steps.count - 1]
            set("flows", present)
            set("terminal", later)
            set("enterprise", present + later)
            if !terminal.isEmpty, present + later > 0 { set("terminalShare", later / (present + later) * 100) }
            own([("", present + later)], enterprise: true)
        }

        mutating func compared() {
            defer { problems += oversized }
            guard let base = take("base") else { return }
            guard base > 0 else { problems.append("base_not_positive"); return }
            let multiples = (data["peers"]?.array ?? []).compactMap { InvestmentSchema.decimal($0.text("multiple")) }.sorted()
            guard let lowest = multiples.first, let highest = multiples.last else { return }
            let middle = multiples.count / 2
            let median = multiples.count % 2 == 1 ? multiples[middle] : (multiples[middle - 1] + multiples[middle]) / 2
            let chosen = [("Low", lowest), ("Median", median), ("High", highest)]
            for (key, value) in chosen { set("multiple" + key, value) }
            own(chosen.map { ($0, base * $1) }, enterprise: data.text("basis") == "enterprise")
        }

        /// From the value of the business to that of its owners, and to one share when their number is given.
        private mutating func own(_ totals: [(String, Decimal)], enterprise: Bool) {
            var debt = Decimal(0)
            if enterprise {
                guard let value = take("debt") else { return }
                debt = value
            }
            let shares = known("shares")
            for (key, total) in totals {
                set("equity" + key, total - debt)
                if let shares, shares > 0 { set("perShare" + key, (total - debt) / shares) }
            }
            if let shares { if shares <= 0 { problems.append("shares_not_positive") } } else { _ = take("shares") }
        }
    }

    /// When the total turns non-negative for good. A cash flow is spread evenly over its period.
    private static func payback(_ flows: [Decimal]) -> Decimal? {
        var total = Decimal(0), result: Decimal?
        for (number, flow) in flows.enumerated() {
            let before = total
            total += flow
            if total < -nothing { result = nil }
            else if result == nil { result = number == 0 || flow == 0 ? 0 : Decimal(number - 1) - before / flow }
        }
        return result
    }

    /// Every rate that makes the net present value zero, lowest first, in percent.
    private static func returns(_ flows: [Decimal]) -> [String] {
        let values = flows.map { Double("\($0)") ?? 0 }
        let size = values.map(abs).max() ?? 1
        var shown: [String] = []
        for rate in roots(values.map { $0 / size }).map({ (1 / $0 - 1) * 100 }).sorted() {
            let label = text(Decimal(string: String(format: "%.4f", rate), locale: Locale(identifier: "en_US_POSIX")) ?? 0)
            if !shown.contains(label) { shown.append(label) }
        }
        return shown
    }

    /// Zeros of a polynomial between `low` and `high`. They lie between the turning points, which are found the same way.
    private static func roots(_ given: [Double]) -> [Double] {
        var terms = given
        while terms.last == 0 { terms.removeLast() }
        guard terms.count >= 2 else { return [] }
        func value(_ x: Double) -> Double {
            var total = 0.0, size = 0.0
            for term in terms.reversed() {
                total = total * x + term
                size = size * x + abs(term)
            }
            // Rounding leaves a remainder where the curve only touches zero.
            return abs(total) <= size * 1e-13 ? 0 : total
        }
        let points = [low] + roots(terms.enumerated().dropFirst().map { Double($0) * $1 }) + [high]
        var found: [Double] = []
        for (left, right) in zip(points, points.dropFirst()) {
            let a = value(left)
            if a == 0 { found.append(left) }
            guard a * value(right) < 0 else { continue }
            var from = left, to = right
            for _ in 0..<80 {
                let middle = (from + to) / 2
                if value(middle) * a > 0 { from = middle } else { to = middle }
            }
            found.append((from + to) / 2)
        }
        if value(high) == 0 { found.append(high) }
        return found
    }
}

/// What is recorded about one metric in one period: a value, or why there is none.
public struct InvestmentKnown: Codable, Equatable, Sendable {
    public var state: String
    public var observation: String?
    public var rev: Int?
    public var value: String?
    /// The company has restated the figure since. `value` stays what was known then.
    public var revised: String?
    public var change: String?
    public var ratio: String?
}

public struct InvestmentDifference: Codable, Equatable, Sendable {
    public var change: String
    /// In percent. Left out for percentages, which are compared in points, and when the base is zero.
    public var ratio: String?
}

public struct InvestmentComparison: Codable, Equatable, Sendable {
    public let metric: String
    public let actual: InvestmentKnown
    public let previous: InvestmentKnown
    public let yearAgo: InvestmentKnown
    public let expected: InvestmentDifference?
    /// below, within or above.
    public let guidance: String?
    /// The result was already recorded when the expectation was written.
    public let late: Bool
}

public struct InvestmentPlanRow: Codable, Equatable, Sendable {
    public let metric: String
    public let period: InvestmentValue
    public let plan: InvestmentKnown
    public let approved: Bool
    public let actual: InvestmentKnown
    public let difference: InvestmentDifference?
    public let variance: String
}

extension InvestmentProject {
    // MARK: Valuations

    /// Amounts are only added up in one unit. Converting is left to the person, who can note the rate and its date.
    func verifyUnits(_ data: InvestmentValue) throws {
        for items in [data["inputs"]?.array ?? []] + (data["scenarios"]?.array ?? []).map({ $0["changes"]?.array ?? [] }) {
            for item in items where item.text("key") != "shares" {
                guard let id = item["observation"]?.string else { continue }
                let metric = record("metric", record("observation", id)?.text("metric") ?? "")?.data
                guard metric?.text("unit") == data.text("unit"), metric?["currency"] == data["currency"] else {
                    throw InvestmentProblem(409, "unit_mismatch", field: item.text("key"), records: ["observation:" + id])
                }
            }
        }
    }

    public func calculate(_ data: InvestmentValue) -> InvestmentValue {
        var used: [String: Int] = [:]
        let result = InvestmentAnalysis.compute(data) { id in
            guard let item = record("observation", id) else { return .problem("missing") }
            used[id] = item.rev
            if isLocked(item) { return .problem("withdrawn") }
            if let missing = item.data?["missing"]?.string { return .problem(missing) }
            if item.text("kind") == "actual", item.data?["confirmed"]?.flag != true { return .problem("unconfirmed") }
            return InvestmentSchema.decimal(item.text("value")).map { .value($0) } ?? .problem("missing")
        }
        return result.setting("used", .list(used.sorted { $0.key < $1.key }.map { [.text($0.key), .int($0.value)] }))
    }

    private func used(_ calculation: InvestmentRecord) -> [(id: String, rev: Int)] {
        (calculation.data?["result"]?["used"]?.array ?? []).compactMap { pair in
            guard pair.array.count == 2, let id = pair.array[0].string, let rev = pair.array[1].integer else { return nil }
            return (id, rev)
        }
    }

    /// True for a version whose result came from a figure that can no longer be shown.
    public func isSealed(_ calculation: InvestmentRecord) -> Bool {
        // The service leaves the result out for someone who may not see a figure in it.
        calculation.data != nil && calculation.data?["result"] == nil
            || used(calculation).contains { versions("observation", $0.id).last.map(isLocked) ?? false }
    }

    /// The figures it used have changed since, or the formula has.
    public func isOutdated(_ calculation: InvestmentRecord) -> Bool {
        guard let result = calculation.data?["result"] else { return false }
        return result["formula"]?.integer != InvestmentAnalysis.formula || used(calculation).contains {
            record("observation", $0.id) == nil || lastChange("observation", $0.id, fields: Self.valueFields) > $0.rev
        }
    }

    // MARK: Comparisons

    private struct Slot: Hashable {
        let metric: String, kind: String, period: InvestmentPeriod
    }

    private func table(_ records: [InvestmentRecord]) -> [Slot: [InvestmentRecord]] {
        var rows: [Slot: [InvestmentRecord]] = [:]
        for item in records {
            guard let period = InvestmentPeriod(item.data?["period"]) else { continue }
            rows[Slot(metric: item.text("metric"), kind: item.text("kind"), period: period), default: []].append(item)
        }
        return rows
    }

    private func matches(_ item: InvestmentRecord, _ metric: InvestmentValue?) -> Bool {
        ["scope", "span"].allSatisfy { (item.data?[$0] ?? metric?[$0]) == metric?[$0] }
    }

    /// What is recorded about one metric in one period, under the metric's own basis.
    private func known(_ table: [Slot: [InvestmentRecord]], _ metric: String, _ period: InvestmentPeriod, kind: String = "actual",
                       basis: InvestmentValue? = nil) -> InvestmentKnown {
        let found = table[Slot(metric: metric, kind: kind, period: period)] ?? [], basis = basis ?? record("metric", metric)?.data
        guard let item = found.first(where: { matches($0, basis) }) else {
            return InvestmentKnown(state: found.isEmpty ? "unrecorded" : "basis")
        }
        let state = isLocked(item) ? "withdrawn" : item.data?["missing"]?.string
            ?? (kind == "actual" && item.data?["confirmed"]?.flag != true ? "unconfirmed" : "value")
        return InvestmentKnown(state: state, observation: item.id, rev: item.rev, value: state == "value" ? item.data?["value"]?.string : nil)
    }

    private func difference(_ cell: InvestmentKnown, _ base: String?, percent: Bool) -> InvestmentDifference? {
        guard let value = cell.value.flatMap(InvestmentSchema.decimal), let base = base.flatMap(InvestmentSchema.decimal) else { return nil }
        let change = value - base, ratio = percent || base == 0 ? nil : change / abs(base) * 100
        return InvestmentDifference(change: InvestmentAnalysis.text(change),
                                    ratio: ratio.flatMap { abs($0) < InvestmentAnalysis.largest ? InvestmentAnalysis.text($0, places: 2) : nil })
    }

    private func isPercent(_ metric: String) -> Bool { record("metric", metric)?.text("unit") == "%" }

    /// The metrics whose result had been recorded in any form before the expectation was written, or with it.
    private func seen(_ preview: InvestmentRecord, _ period: InvestmentPeriod) -> Set<String> {
        let pointed = Set(snapshotRecords(of: preview).filter { $0.type == "observation" }.map { $0.id + "@" + String($0.rev) })
        return Set(observationVersions.compactMap { item in
            guard item.text("kind") == "actual", item.data?["value"] != nil, InvestmentPeriod(item.data?["period"]) == period,
                  item.seq < preview.seq || pointed.contains(item.id + "@" + String(item.rev)),
                  let metric = record("metric", item.text("metric"))?.data, matches(item, metric) else { return nil }
            return item.text("metric")
        })
    }

    /// Results beside what was frozen before them. Earlier figures keep the version of that moment.
    public func compare(_ preview: InvestmentRecord) -> [InvestmentComparison] {
        guard let period = InvestmentPeriod(preview.data?["period"]) else { return [] }
        let frozen = table(snapshotRecords(of: preview).filter { $0.type == "observation" && $0.data != nil })
        let live = table(current("observation")), seen = seen(preview, period)
        return (preview.data?["items"]?.array ?? []).map { item in
            let metric = item.text("metric"), percent = isPercent(metric), actual = known(live, metric, period)
            func earlier(_ period: InvestmentPeriod) -> InvestmentKnown {
                var then = known(frozen, metric, period)
                let now = known(live, metric, period)
                if let value = now.value, value != then.value { then.revised = value }
                let change = difference(actual, then.value, percent: percent)
                then.change = change?.change
                then.ratio = change?.ratio
                return then
            }
            var guidance: String?
            if let value = actual.value.flatMap(InvestmentSchema.decimal) {
                let low = InvestmentSchema.decimal(item.text("low")), high = InvestmentSchema.decimal(item.text("high"))
                if let low, value < low { guidance = "below" }
                else if let high, value > high { guidance = "above" }
                else if low != nil || high != nil { guidance = "within" }
            }
            return InvestmentComparison(metric: metric, actual: actual, previous: earlier(period.previous), yearAgo: earlier(period.yearAgo),
                                        expected: difference(actual, item["expected"]?.string, percent: percent), guidance: guidance,
                                        late: seen.contains(metric))
        }
    }

    /// Forecasts beside results. An enterprise project measures against what the last approval rested on.
    public func plan() -> [InvestmentPlanRow] {
        let approval = current("decision").last { ["approved", "conditional"].contains($0.text("conclusion")) }
        let pointed = (approval.map(snapshotRecords) ?? []).filter { $0.data != nil }
        // Changing or deleting a forecast afterwards doesn't take it out of what was approved.
        let approved = pointed.filter { $0.type == "observation" && $0.text("kind") == "forecast" }, names = Set(approved.map(\.id))
        let bases = Dictionary(pointed.filter { $0.type == "metric" }.map { ($0.id, $0.data) }, uniquingKeysWith: { $1 })
        let figures = current("observation"), live = table(figures)
        var reasons: [Slot: String] = [:]
        for item in current("variance") {
            if let period = InvestmentPeriod(item.data?["period"]) { reasons[Slot(metric: item.text("metric"), kind: "", period: period)] = item.id }
        }
        return (approved + figures.filter { $0.text("kind") == "forecast" && !names.contains($0.id) }).compactMap { item -> InvestmentPlanRow? in
            let metric = item.text("metric"), old = names.contains(item.id), now = record("metric", metric)?.data
            guard let basis = old ? bases[metric] ?? nil : now, let period = InvestmentPeriod(item.data?["period"]), matches(item, basis) else { return nil }
            let planned = known(table([item]), metric, period, kind: "forecast", basis: basis)
            var actual = known(live, metric, period, basis: basis)
            if let now, ["unit", "currency"].contains(where: { now[$0] != basis[$0] }), actual.state != "unrecorded" { actual = InvestmentKnown(state: "basis") }
            return InvestmentPlanRow(metric: metric, period: item.data?["period"] ?? .null, plan: planned, approved: old,
                                     actual: actual, difference: difference(actual, planned.value, percent: basis.text("unit") == "%"),
                                     variance: reasons[Slot(metric: metric, kind: "", period: period)] ?? "")
        }.sorted {
            ($0.metric, $0.period.text("end"), $0.plan.observation ?? "") < ($1.metric, $1.period.text("end"), $1.plan.observation ?? "")
        }
    }

    /// The metric as a row was measured: as approved, or as it last was when it has been deleted since.
    public func metric(of row: InvestmentPlanRow) -> InvestmentRecord? {
        let approval = row.approved ? current("decision").last { ["approved", "conditional"].contains($0.text("conclusion")) } : nil
        return approval.flatMap { snapshotRecords(of: $0).last { $0.type == "metric" && $0.id == row.metric && $0.data != nil } }
            ?? versions("metric", row.metric).last { $0.data != nil }
    }

    // MARK: Investigations

    private static let moves = ["draft": ["draft", "approved"], "approved": ["approved", "running", "stopped"],
                                "running": ["running", "paused", "completed", "stopped"], "paused": ["paused", "running", "stopped"],
                                "completed": ["completed"], "stopped": ["stopped"]]

    /// What was approved is what runs. Later rounds may only add questions to materials that were approved.
    func verifyPlan(_ record: InvestmentRecord, old: InvestmentValue?, _ data: InvestmentValue) throws {
        let state = data.text("state"), steps = data["steps"]?.array ?? []
        guard let old else {
            guard state == "draft" else { throw InvestmentSchema.bad("state") }
            return
        }
        guard Self.moves[old.text("state")]?.contains(state) == true else {
            throw InvestmentProblem(409, "investigation_state", field: "state", records: [record.key])
        }
        // Two computers working on one plan would pay for each step twice. Anyone may stop it.
        guard old.text("state") != "running" || state == "stopped" || old["lease"]?.integer ?? 0 <= record.at || old["device"] == data["device"] else {
            throw InvestmentProblem(409, "investigation_running", field: "device", records: [record.key])
        }
        if old.text("state") == "draft" {
            if state == "approved" { try verifyQueries(data, steps) }
            return
        }
        func plan(_ step: InvestmentValue) -> [InvestmentValue?] { ["key", "question", "kind", "materials", "query", "round"].map { step[$0] } }
        let before = old["steps"]?.array ?? [], added = steps.dropFirst(before.count)
        let approved = Set(before.flatMap { $0.strings("materials") })
        guard ["question", "limits", "model", "entity"].allSatisfy({ old[$0] == data[$0] }),
              steps.count >= before.count, zip(before, steps).allSatisfy({ plan($0) == plan($1) }),
              added.allSatisfy({ $0.text("kind") == "materials" && $0["round"]?.integer ?? 0 >= 2 && approved.isSuperset(of: $0.strings("materials")) }),
              added.isEmpty || old.text("state") == "running" else {
            throw InvestmentProblem(409, "plan_locked", field: "steps", records: [record.key])
        }
        // What was spent and finished stays so.
        let finished = ["done", "skipped"]
        guard let cost = InvestmentSchema.decimal(data.text("cost")), cost >= InvestmentSchema.decimal(old.text("cost")) ?? 0 else { throw InvestmentSchema.bad("cost") }
        guard ["elapsed", "round"].allSatisfy({ data[$0]?.integer ?? 0 >= old[$0]?.integer ?? 0 }) else { throw InvestmentSchema.bad("elapsed") }
        guard zip(before, steps).allSatisfy({ !finished.contains($0.text("state")) || $0["state"] == $1["state"] }) else { throw InvestmentSchema.bad("steps") }
        if state == "running", old.text("state") != "running" { try verifyQueries(data, steps.filter { !finished.contains($0.text("state")) }) }
    }

    private func verifyQueries(_ data: InvestmentValue, _ steps: [InvestmentValue]) throws {
        for step in steps where step["query"] != nil {
            guard info.data["external"]?.flag == true else { throw InvestmentProblem(409, "external_off", field: "external") }
            guard secrets(in: [step.text("query"), step.text("question"), data.text("entity")].joined(separator: "\n")).isEmpty else {
                throw InvestmentProblem(409, "secret_in_query", field: "query")
            }
        }
    }

    /// The confidential words of this project that a text contains, whatever their case, width or spacing.
    public func secrets(in text: String) -> [String] {
        func plain(_ text: String) -> String {
            let folded = text.precomposedStringWithCompatibilityMapping.lowercased().replacingOccurrences(of: "ß", with: "ss").replacingOccurrences(of: "ς", with: "σ")
            let unseen = Set("\u{200B}\u{200C}\u{200D}\u{2060}\u{FEFF}".unicodeScalars)
            return String(String.UnicodeScalarView(folded.unicodeScalars.filter { !$0.properties.isWhitespace && !unseen.contains($0) }))
        }
        let text = plain(text)
        return info.data.strings("secrets").filter { text.contains(plain($0)) }
    }
}
