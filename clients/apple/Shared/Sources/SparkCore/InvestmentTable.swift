import Foundation

/// Figures in a CSV file, one on each line. Units are never guessed or converted, and a line that can't be read is named.
public struct InvestmentTable: Sendable {
    public struct Row: Sendable {
        public let line: Int
        public let metric, unit, currency, kind, value, note: String
        public let period: InvestmentValue
        /// Nil when the column was left empty. A known metric then keeps its own.
        public let scope, span: String?
    }

    public let rows: [Row]
    public let problems: [String]
    /// Columns that mean nothing here.
    public let unused: [String]

    public static let columns = ["指标", "单位", "币种", "期间", "类型", "数值", "口径", "单季或累计", "备注"]
    /// Starts with the mark by which spreadsheets recognise UTF-8.
    public static let template = "\u{FEFF}" + columns.joined(separator: ",") + "\r\n"

    private static let names: [[String]] = [
        ["指标", "指标名称", "metric"], ["单位", "unit"], ["币种", "货币", "currency"], ["期间", "报告期", "period"], ["类型", "kind", "type"], ["数值", "值", "value"],
        ["口径", "scope"], ["单季或累计", "单期或累计", "span"], ["备注", "说明", "note"]
    ]
    private static let kinds = ["": "actual", "实际": "actual", "actual": "actual", "预测": "forecast", "forecast": "forecast"]
    private static let scopes = ["合并": "consolidated", "consolidated": "consolidated", "母公司": "parent", "parent": "parent", "分部": "segment", "segment": "segment", "单体": "entity", "entity": "entity"]
    private static let spans = ["单季": "single", "单期": "single", "single": "single", "累计": "cumulative", "cumulative": "cumulative", "时点": "instant", "期末": "instant", "instant": "instant"]

    /// Nil when the first line doesn't name the four columns that are needed. `today` is a day such as 2026-12-24.
    public static func read(_ text: String, today: String) -> InvestmentTable? {
        let lines = cells(text)
        guard let first = lines.firstIndex(where: { !$0.cells.allSatisfy(\.isEmpty) }) else { return nil }
        let header = lines[first].cells.map(InvestmentSorting.fold)
        let places = names.map { names in header.indices.filter { names.contains(header[$0]) } }
        guard places.allSatisfy({ $0.count <= 1 }), [0, 1, 3, 5].allSatisfy({ places[$0].count == 1 }) else { return nil }
        var rows: [Row] = [], problems: [String] = []
        let unknown = header.indices.filter { index in !header[index].isEmpty && !places.contains([index]) }.map { lines[first].cells[$0] }
        for (line, cells) in lines[(first + 1)...] where !cells.allSatisfy(\.isEmpty) {
            func cell(_ n: Int) -> String { places[n].first.flatMap { cells.indices.contains($0) ? cells[$0] : nil } ?? "" }
            do {
                guard cells.count <= header.count || cells[header.count...].allSatisfy(\.isEmpty) else { throw Problem("列数比表头多。数值里有逗号时，请加上引号") }
                rows.append(try row(line, cell, today))
            } catch { problems.append("第 \(line) 行：" + ((error as? Problem)?.text ?? "内容不正确") + "。") }
        }
        return .init(rows: rows, problems: problems, unused: unknown)
    }

    private struct Problem: Error { let text: String; init(_ text: String) { self.text = text } }

    private static func row(_ line: Int, _ cell: (Int) -> String, _ today: String) throws -> Row {
        let metric = cell(0), unit = cell(1).replacingOccurrences(of: "％", with: "%"), currency = InvestmentSorting.fold(cell(2)).uppercased()
        guard !metric.isEmpty, metric.count <= 120 else { throw Problem("没有指标名称，或名称超过 120 字") }
        guard !unit.isEmpty, unit.count <= 40 else { throw Problem("没有单位，或单位超过 40 字") }
        guard currency.isEmpty || currency.wholeMatch(of: /[A-Z]{3}/) != nil else { throw Problem("币种「\(cell(2))」不是三个字母的代码，例如 CNY") }
        guard let period = period(cell(3)) else { throw Problem("看不懂期间「\(cell(3))」。请写成 2026Q3、2026H1、2026-09 或 2026") }
        guard let kind = kinds[InvestmentSorting.fold(cell(4))] else { throw Problem("类型「\(cell(4))」不是「实际」或「预测」") }
        guard kind == "forecast" || period.text("end") <= today else { throw Problem("期间还没有结束，不能记为实际数值。预测请在「类型」里写明") }
        guard let value = number(cell(5), percent: unit == "%") else { throw Problem(cell(5).isEmpty ? "没有数值" : "看不懂数值「\(cell(5))」。负数请用减号") }
        func choice(_ n: Int, _ known: [String: String], _ name: String) throws -> String? {
            let text = InvestmentSorting.fold(cell(n))
            guard !text.isEmpty else { return nil }
            guard let value = known[text] else { throw Problem("看不懂\(name)「\(cell(n))」") }
            return value
        }
        let note = cell(8)
        guard note.unicodeScalars.count <= 1500 else { throw Problem("备注超过 1500 字") }
        return .init(line: line, metric: metric, unit: unit, currency: currency, kind: kind, value: value, note: note, period: period,
                     scope: try choice(6, scopes, "口径"), span: try choice(7, spans, "单季或累计"))
    }

    static func number(_ text: String, percent: Bool) -> String? {
        var text = InvestmentSorting.fold(text).replacingOccurrences(of: "\u{2212}", with: "-")
        if percent, text.hasSuffix("%") { text = String(text.dropLast()).trimmingCharacters(in: .whitespaces) }
        if text.first == "+" { text.removeFirst() }
        if text.wholeMatch(of: /-?[0-9]{1,3}(?:,[0-9]{3})+(?:\.[0-9]+)?/) != nil { text = text.replacingOccurrences(of: ",", with: "") }
        return InvestmentSchema.decimal(text) == nil ? nil : text
    }

    /// Calendar periods. A company with another fiscal year can change the last day afterwards.
    static func period(_ text: String) -> InvestmentValue? {
        let text = InvestmentSorting.fold(text).replacingOccurrences(of: " ", with: "")
        guard let match = text.wholeMatch(of: /((?:19|20|21)[0-9]{2})年?(?:q([1-4])|h([12])|-?(0[1-9]|1[0-2])|([1-9]|1[0-2])月|第?([1-4一二三四])季度|(上|下)半年)?/),
              let year = Int(match.output.1) else { return nil }
        let part = match.output, chinese = ["一": 1, "二": 2, "三": 3, "四": 4]
        // 202609 without a mark in between could be anything.
        if part.4 != nil, !text.contains("-"), !text.contains("年") { return nil }
        let type: String, n: Int
        if let quarter = part.2 ?? part.6 { (type, n) = ("quarter", Int(quarter) ?? chinese[String(quarter)] ?? 1) }
        else if let half = part.3 { (type, n) = ("half", Int(half) ?? 1) }
        else if let half = part.7 { (type, n) = ("half", half == "上" ? 1 : 2) }
        else if let month = part.4 ?? part.5 { (type, n) = ("month", Int(month) ?? 1) }
        else { (type, n) = ("year", 1) }
        let month = ["year": 12, "half": 6, "quarter": 3, "month": 1][type]! * n
        let end = (28...31).reversed().lazy.map { String(format: "%04d-%02d-%02d", year, month, $0) }.first(where: InvestmentSchema.isDate) ?? ""
        return ["type": .text(type), "year": .int(year), "n": .int(n), "end": .text(end)]
    }

    /// Cells of every line, with the number of the line it starts on. Quotes keep separators and line breaks together.
    static func cells(_ text: String) -> [(line: Int, cells: [String])] {
        let text = SparkText.normalizeLineEndings(text).replacingOccurrences(of: "\u{FEFF}", with: "")
        let head = text.split(separator: "\n", maxSplits: 1).first ?? ""
        let mark: Character = [",", "\t", ";", "，"].max { a, b in head.filter { $0 == a }.count < head.filter { $0 == b }.count } ?? ","
        var result: [(Int, [String])] = [], cells: [String] = [], cell = "", quoted = false, closed = false, line = 1, start = 1
        func endCell() { cells.append(SparkText.trimECMAScriptWhitespace(cell)); cell = ""; closed = false }
        for character in text {
            if quoted {
                if character == "\"" { quoted = false; closed = true } else { cell.append(character) }
            } else if character == "\"", closed || cell.allSatisfy(\.isWhitespace) {
                // Two quotes inside a quoted cell stand for one.
                if closed { cell.append("\"") } else { cell = "" }
                quoted = true
            } else if character == mark { endCell() }
            else if character == "\n" {
                endCell()
                result.append((start, cells))
                cells = []
                start = line + 1
            } else { cell.append(character) }
            if character == "\n" { line += 1 }
        }
        if !cell.isEmpty || !cells.isEmpty { endCell(); result.append((start, cells)) }
        return result
    }

    // MARK: Taking figures into a project

    public struct Merge: Sendable {
        /// Metrics come before the figures that need them.
        public var changes: [InvestmentChange] = []
        public var added = 0
        public var metrics: [String] = []
        /// Already recorded with the same value.
        public var same = 0
        public var problems: [String] = []
    }

    /// A figure keeps its identity, so importing the same file again adds nothing. What the project already says is never overwritten.
    public static func merge(_ files: [(name: String, table: InvestmentTable)], into project: InvestmentProject, confirmed: Bool) -> Merge {
        struct Placed { let file: Int, row: Row, metric: String, scope: String, span: String, own: InvestmentRecord?; let key: String }
        var result = Merge(), fresh: [String: (id: String, row: Row, data: InvestmentValue)] = [:], order: [String] = [], placed: [Placed] = []
        for (number, file) in files.enumerated() {
            func refuse(_ row: Row, _ text: String) { result.problems.append("\(file.name) 第 \(row.line) 行：" + text) }
            for row in file.table.rows {
                let namesakes = project.current("metric").filter { SparkText.trimECMAScriptWhitespace($0.text("name")) == row.metric }
                let fitting = namesakes.filter { $0.text("unit") == row.unit && (row.currency.isEmpty || $0.text("currency") == row.currency) }
                let id: String, data: InvestmentValue?
                if let metric = fitting.first, fitting.count == 1 { (id, data) = (metric.id, metric.data) }
                else if !namesakes.isEmpty {
                    let basis = namesakes.map { [$0.text("unit"), $0.text("currency")].filter { !$0.isEmpty }.joined(separator: " ") }.joined(separator: "、")
                    refuse(row, fitting.isEmpty ? "项目里的「\(row.metric)」用的是 \(basis)，和这一行不同。不会换算，请先改成一致。" : "项目里有几个「\(row.metric)」，无法确定放进哪一个。")
                    continue
                } else if let known = fresh[row.metric] {
                    guard known.row.unit == row.unit, row.currency.isEmpty || known.row.currency == row.currency else {
                        refuse(row, "「\(row.metric)」前面用的单位或币种和这一行不同。")
                        continue
                    }
                    (id, data) = (known.id, known.data)
                } else {
                    id = "csv-" + InvestmentText.digest([row.metric, row.unit, row.currency].joined(separator: "|")).prefix(24)
                    data = InvestmentValue.object(["name": .text(row.metric), "unit": .text(row.unit), "scope": .text(row.scope ?? "consolidated"), "span": .text(row.span ?? "single")])
                        .setting("currency", row.currency.isEmpty ? nil : .text(row.currency))
                    fresh[row.metric] = (id, row, data ?? .null)
                    order.append(row.metric)
                }
                let scope = row.scope ?? data?.text("scope") ?? "", span = row.span ?? data?.text("span") ?? ""
                let key = [id, InvestmentPeriod(row.period)?.key ?? "", row.kind, scope, span].joined(separator: "|")
                let own = project.current("observation").first {
                    $0.text("metric") == id && $0.text("kind") == row.kind && InvestmentPeriod($0.data?["period"]) == InvestmentPeriod(row.period)
                        && ($0.data?["scope"]?.string ?? data?.text("scope")) == scope && ($0.data?["span"]?.string ?? data?.text("span")) == span
                }
                placed.append(.init(file: number, row: row, metric: id, scope: scope, span: span, own: own, key: key))
            }
        }
        var used = Set<String>(), figures: [InvestmentChange] = [], seen = Set<String>()
        let twins = Dictionary(grouping: placed, by: \.key)
        for item in placed {
            let row = item.row, place = "\(files[item.file].name) 第 \(row.line) 行：", value = InvestmentSchema.decimal(row.value)
            // Two lines that disagree about one figure: neither is taken.
            guard twins[item.key]?.allSatisfy({ InvestmentSchema.decimal($0.row.value) == value }) == true else {
                result.problems.append(place + "同一指标和期间有几个不同的数值，都没有导入。")
                continue
            }
            guard seen.insert(item.key).inserted else { continue }
            if let own = item.own {
                if project.isLocked(own) { result.problems.append(place + "项目里已有这一期的数值，它依据的材料你无权查看。没有改动。") }
                else if InvestmentSchema.decimal(own.text("value")) == value { result.same += 1 }
                else { result.problems.append(place + "项目里已有这一期的数值 \(own.data?["value"]?.string ?? "（没有数值）")，这里是 \(row.value)。没有改动，需要时请在「指标」里更正。") }
                continue
            }
            let id = "csv-" + InvestmentText.digest(item.key).prefix(24), metric = project.record("metric", item.metric)?.data ?? fresh[row.metric]?.data
            let source = "从「\(files[item.file].name)」第 \(row.line) 行导入"
            var data: InvestmentValue = ["metric": .text(item.metric), "period": row.period, "kind": .text(row.kind), "value": .text(row.value), "confirmed": .bool(confirmed),
                                         "note": .text(row.note.isEmpty ? source : row.note + "\n" + source)]
            if item.scope != metric?.text("scope") { data = data.setting("scope", .text(item.scope)) }
            if item.span != metric?.text("span") { data = data.setting("span", .text(item.span)) }
            guard (try? InvestmentSchema.validate("observation", data)) != nil else {
                result.problems.append(place + "内容不符合格式，没有导入。")
                continue
            }
            figures.append(.init("observation", id, base: project.versions("observation", id).last?.rev ?? 0, data))
            used.insert(item.metric)
            result.added += 1
        }
        for name in order {
            guard let metric = fresh[name], used.contains(metric.id) else { continue }
            result.changes.append(.init("metric", metric.id, base: project.versions("metric", metric.id).last?.rev ?? 0, metric.data))
            result.metrics.append(name + "（" + metric.row.unit + "）")
        }
        result.changes += figures
        return result
    }
}
