import Foundation
import Testing
@testable import SparkCore

/// The same samples run against the service in tests/integration/test_investment_rules.py.
struct InvestmentTests {
    private static let folder = (0..<6).reduce(URL(fileURLWithPath: #filePath)) { url, _ in url.deletingLastPathComponent() }
        .appendingPathComponent("contracts/schemas/investment", isDirectory: true)

    private static func load(_ name: String) throws -> InvestmentValue {
        try JSONDecoder().decode(InvestmentValue.self, from: Data(contentsOf: folder.appendingPathComponent(name + ".json")))
    }

    private static func project(_ kind: String = "security", _ settings: InvestmentValue = [:]) -> InvestmentProject {
        InvestmentProject(id: "p1", info: InvestmentInfo(kind: kind, lead: "m1", seq: 1, data: [
            "name": "云川半导体", "timezone": "Asia/Shanghai", "external": settings["external"] ?? false, "secrets": settings["secrets"] ?? [],
            "subjects": .list((settings["named"]?.array ?? []).map { ["id": $0, "name": $0] })]))
    }

    @Test func anOptionStoredInACompetitionProjectStillOpens() throws {
        var project = Self.project("competition")
        let kept = InvestmentRecord(type: "option", id: "o1", rev: 1, at: 1, author: "m1", seq: 2, data: ["name": "跟进降价"])
        project.apply(InvestmentCommit(at: 1, items: [.init(record: kept)]))
        #expect(project.current("option").map { $0.text("name") } == ["跟进降价"])
        #expect(throws: InvestmentProblem.self) {
            try project.stage([InvestmentChange("option", "o2", ["name": "跟进降价"])], author: "m1", members: ["m1"], now: 2) { _ in nil }
        }
        let removed = try project.stage([InvestmentChange("option", "o1", base: 1, nil)], author: "m1", members: ["m1"], now: 2) { _ in nil }
        #expect(removed.first?.data == nil)
    }

    private static func decode<T: Decodable>(_ value: InvestmentValue) throws -> T {
        try JSONDecoder().decode(T.self, from: JSONEncoder().encode(value))
    }

    private static func change(_ item: InvestmentValue) -> InvestmentChange {
        InvestmentChange(item.text("type"), item.text("id"), base: item["base"]?.integer ?? 0, item["data"])
    }

    @Test func bundledQuestionsMatchContract() throws {
        let contract = try InvestmentQuestions.decode(Data(contentsOf: Self.folder.appendingPathComponent("questions.json")))
        #expect(!contract.isEmpty && InvestmentQuestions.topics == contract)
        // Projects saved before the rename keep their template.
        #expect(InvestmentQuestions.topic("投资策略")?.name == "策略研究" && InvestmentQuestions.current("政策研究") == "政策研究")
        for topic in contract {
            // One write takes 20 changes, so a whole list must fit.
            #expect(topic.questions.count <= 20 && Set(topic.questions.map(\.question)).count == topic.questions.count)
            for item in topic.questions {
                try InvestmentSchema.validate("task", ["question": .text(item.question), "evidence": .text(item.evidence),
                                                       "owner": "m1", "blocking": false, "state": "open"])
            }
        }
    }

    @Test func bundledStartersMatchContract() throws {
        let contract = try InvestmentStarters.decode(Data(contentsOf: Self.folder.appendingPathComponent("starters.json")))
        #expect(!contract.isEmpty && contract.count <= 20 && InvestmentStarters.metrics == contract)
        for item in contract { for currency in ["", "CNY", "USD", "EUR"] { try InvestmentSchema.validate("metric", item.data(currency: currency)) } }
        #expect(contract[0].data(currency: "USD") == ["name": "营业收入", "scope": "consolidated", "span": "single", "unit": "亿美元", "currency": "USD"])
    }

    @Test func commonNamesOfMetricsComeWithAHint() throws {
        let contract = try JSONDecoder().decode(InvestmentStarters.Table.self, from: Data(contentsOf: Self.folder.appendingPathComponent("starters.json")))
        #expect(!contract.definitions.isEmpty && InvestmentStarters.table == contract)
        #expect(InvestmentStarters.hints(for: "季度 gmv").count == 1 && InvestmentStarters.hints(for: "研发费用率").isEmpty)
    }

    @Test func aSubjectKeepsItsRecordsUnderANewName() throws {
        var project = Self.project("competition", ["named": ["s1", "s2"]])
        let metric: InvestmentValue = ["name": "毛利率", "unit": "%", "scope": "consolidated", "span": "single", "subject": "s1"]
        for record in try project.stage([InvestmentChange("metric", "gm", metric)], author: "m1", members: ["m1"], now: 10, text: { _ in nil }) {
            project.apply(InvestmentCommit(at: 10, items: [.init(record: record)]))
        }
        try project.verifySubjects(project.info.data.setting("subjects", [["id": "s1", "name": "甲集团"]]))
        #expect { try project.verifySubjects(project.info.data.setting("subjects", [["id": "s2", "name": "乙"]])) } throws: {
            ($0 as? InvestmentProblem)?.reason == "subject_in_use" && ($0 as? InvestmentProblem)?.records == ["metric:gm"]
        }
        #expect(throws: InvestmentProblem.self) {
            try InvestmentSchema.validProject(["name": "甲", "timezone": "UTC", "subjects": [["id": "s1", "name": "甲"], ["id": "s1", "name": "乙"]]])
        }
    }

    @Test func aListOfCompaniesIsReadLineByLine() {
        let (found, problems) = InvestmentStarters.companies(in: "名称,代码,市场,币种\r\n云川半导体，688000，A股\n\"Alpha\"\tALP\t美股\n\n,600000,A股\n海成集团,00001,港股,usd\n甲,1,2,CNY,5")
        #expect(found.map(\.name) == ["云川半导体", "Alpha", "海成集团"] && found.map(\.currency) == ["CNY", "USD", "USD"])
        #expect(found.map(\.line) == [2, 3, 6] && problems.count == 2)
        #expect(found[0].subject == ["name": "云川半导体", "code": "688000", "market": "A股", "currency": "CNY"])
        let many = InvestmentStarters.companies(in: (1...60).map { "公司\($0)" }.joined(separator: "\n"))
        #expect(many.found.count == 50 && many.problems.count == 1)
        // A name may hold a comma. From a spreadsheet only tabs part the cells.
        #expect(InvestmentStarters.companies(in: "甲,1,美国\n乙,2,香港\n丙,3,内地").found.map(\.currency) == ["USD", "HKD", "CNY"])
        #expect(InvestmentStarters.region("美股") == InvestmentStarters.region("美国"))
        let commas = InvestmentStarters.companies(in: "Apple, Inc.\tAAPL\t美股\n\"Alphabet, Inc.\",GOOG,美股\nApple, Inc.\tAAPL\t美股\nMeta, Inc.,META,美股")
        #expect(commas.found.map(\.name) == ["Apple, Inc.", "Alphabet, Inc."] && commas.found.map(\.code) == ["AAPL", "GOOG"])
        #expect(commas.found.map(\.currency) == ["USD", "USD"] && commas.problems.count == 1)
    }

    @Test func bundledSchemaMatchesContract() throws {
        #expect(InvestmentSchema.table == (try Self.load("records")))
    }

    @Test func samplesFollowTheSchema() throws {
        for sample in try Self.load("samples")["samples"]?.array ?? [] {
            let name = Comment(rawValue: sample.text("name"))
            do {
                try InvestmentSchema.validate(sample.text("type"), sample["data"] ?? .null)
                #expect(sample["ok"]?.flag == true, name)
            } catch let problem as InvestmentProblem {
                #expect(sample["ok"]?.flag == false, name)
                #expect(problem.field == sample.text("field"), name)
            }
        }
    }

    @Test func conditionsFollowTheTable() throws {
        for sample in try Self.load("conditions")["cases"]?.array ?? [] {
            var project = Self.project()
            var changes = [InvestmentChange("metric", "gm", sample["metric"]), InvestmentChange("condition", "c1", sample["condition"])]
            for (index, row) in (sample["observations"]?.array ?? []).enumerated() {
                changes.append(InvestmentChange("observation", "o\(index)", row))
            }
            let records = try project.stage(changes, author: "m1", members: ["m1"], now: 10) { _ in nil }
            project.apply(InvestmentCommit(at: 10, items: records.map { .init(record: $0) }))
            let result = project.evaluate(try #require(project.record("condition", "c1")))
            let name = Comment(rawValue: sample.text("name"))
            #expect(result.outcome.rawValue == sample.text("outcome"), name)
            #expect(Dictionary(uniqueKeysWithValues: result.window.map { ($0.period, $0.state.rawValue) })
                == sample["window"]?.fields.compactMapValues(\.string), name)
        }
    }

    @Test func scenariosPlayOut() throws {
        for scenario in try Self.load("scenarios")["scenarios"]?.array ?? [] {
            var project = Self.project(scenario.text("kind"), scenario)
            var texts: [String: String] = [:]
            var now = 100
            for material in scenario["materials"]?.array ?? [] {
                let text = InvestmentText(body: material.text("text"))
                texts[text.digest] = text.frozen
                project.apply(InvestmentCommit(at: now, items: [.init(material: InvestmentMaterial(
                    id: material.text("id"), owner: "m1", kind: "document", resource: material.text("id"), digest: text.digest,
                    title: material.text("id"), origin: material.text("origin"), added: now, model: .local, seq: project.seq + 1))]))
            }
            for (index, step) in (scenario["steps"]?.array ?? []).enumerated() {
                now = step["now"]?.integer ?? now + 1
                let name = Comment(rawValue: "\(scenario.text("name")) 第 \(index + 1) 步")
                let open = project.openSignals.first?.id ?? ""
                do {
                    var records: [InvestmentRecord]
                    if let id = step["withdraw"]?.string {
                        var material = try #require(project.materials[id])
                        if let expected = step["excerpts"] {
                            let kept = project.excerpts(id, InvestmentText(try #require(texts[material.digest])))
                            #expect(InvestmentValue.object(kept.mapValues { .text($0) }) == expected, name)
                        }
                        material.withdrawn = now
                        material.seq = project.seq + 1
                        project.apply(InvestmentCommit(at: now, items: [.init(material: material)]))
                        var copy = project
                        records = copy.refreshSignals(now: now)
                    } else {
                        let changes = (step["changes"]?.array ?? []).map { item -> InvestmentChange in
                            let change = Self.change(item)
                            guard change.data?.text("signal") == "$signal" else { return change }
                            return InvestmentChange(change.type, change.id, base: change.base, change.data?.setting("signal", .text(open)))
                        }
                        records = try project.stage(changes, author: step["author"]?.string ?? "m1", members: ["m1", "m2", "m3"], now: now) { texts[$0.digest] }
                    }
                    #expect(step["error"] == nil, name)
                    #expect(records.map(\.seq) == Array((project.seq + 1)..<(project.seq + 1 + records.count)), name)
                    project.apply(InvestmentCommit(at: now, items: records.map { .init(record: $0) }))
                } catch let problem as InvestmentProblem {
                    #expect(problem.reason == step.text("error"), name)
                }
                if let expected = step["signals"]?.array {
                    let actual = project.current("signal").map { signal -> InvestmentValue in
                        ["condition": .text(signal.text("condition")), "result": .text(signal.text("result")),
                         "standing": .text(signal.text("standing")), "corrected": signal.data?["corrected"] ?? .null]
                    }
                    #expect(actual == expected, name)
                }
                for (id, count) in step["counts"]?.fields ?? [:] {
                    #expect(project.countedSubjects(try #require(project.record("condition", id))).count == count.integer, name)
                }
                if let expected = step["blocking"]?.array {
                    #expect(project.blocking.map(\.key) == expected.compactMap(\.string), name)
                }
                if let expected = step["reminders"]?.array {
                    #expect(project.openSignals.map { $0.text("condition") } == expected.compactMap(\.string), name)
                }
                for (id, expected) in step["readable"]?.fields ?? [:] {
                    #expect(project.isReadable(id) == expected.flag, name)
                }
                for (id, expected) in step["locked"]?.fields ?? [:] {
                    #expect(project.isLocked(try #require(project.versions("observation", id).last)) == expected.flag, name)
                }
                for (key, counts) in step["sources"]?.fields ?? [:] {
                    let parts = key.split(separator: ":").map(String.init)
                    let evidence = project.evidence(for: parts[0], parts[1]).map(\.evidence)
                    #expect([evidence.count, project.sources(evidence).count] == counts.array.compactMap(\.integer), name)
                }
                for (key, rev) in step["snapshot"]?.fields ?? [:] {
                    let decision = try #require(project.current("decision").last)
                    #expect(project.snapshotRecords(of: decision).first { $0.key == key }?.rev == rev.integer, name)
                }
                for (id, rows) in step["compare"]?.fields ?? [:] {
                    let expected: [InvestmentComparison] = try Self.decode(rows)
                    #expect(project.compare(try #require(project.record("preview", id))) == expected, name)
                }
                if let rows = step["plan"] {
                    let expected: [InvestmentPlanRow] = try Self.decode(rows)
                    #expect(project.plan() == expected, name)
                }
                for (id, result) in step["results"]?.fields ?? [:] {
                    #expect(project.record("calculation", id)?.data?["result"] == result, name)
                }
                if let expected = step["hidden"] {
                    #expect(project.current("finding").filter { !project.isShown($0) }.map(\.id) == expected.array.compactMap(\.string), name)
                }
                if let expected = step["sealed"] {
                    #expect(project.current("calculation").filter(project.isSealed).map(\.id) == expected.array.compactMap(\.string), name)
                }
                for (id, expected) in step["reviews"]?.fields ?? [:] {
                    let expected: InvestmentRound = try Self.decode(expected)
                    #expect(project.state(of: try #require(project.record("round", id)), at: now) == expected, name)
                }
                for (id, expected) in step["memo"]?.fields ?? [:] {
                    let parts = project.parts(of: try #require(project.record("memo", id)))
                    for (key, records) in ["options": parts.options, "outlooks": parts.outlooks, "valuations": parts.valuations, "assumptions": parts.assumptions,
                                           "prerequisites": parts.prerequisites, "tranches": parts.tranches, "gaps": parts.gaps, "dissent": parts.dissent, "replies": parts.replies] {
                        #expect(records.map { .list([.text($0.type), .text($0.id), .int($0.rev)]) } == expected[key]?.array, name)
                    }
                    #expect(parts.waiting.map(\.id) == expected.strings("waiting") && parts.cancelled.map(\.id) == expected.strings("cancelled"), name)
                    let changes: InvestmentMemoChanges? = try expected["changes"].map(Self.decode)
                    #expect(parts.changes == changes, name)
                }
                for (viewer, expected) in step["views"]?.fields ?? [:] {
                    let seen = project.current("opinion").filter { project.isVisible($0, to: viewer, at: now) }.map { "\($0.id)@\($0.rev)" }
                    #expect(seen == expected.array.compactMap(\.string), name)
                }
                if let expected = step["due"] {
                    #expect(project.due(on: expected.text("day"), viewer: "m1").map(\.id) == expected.strings("keys"), name)
                }
                if let expected = step["passed"] {
                    let found = project.passed.map { InvestmentValue.object(["decision": .text($0.decision.id), "outcome": .text($0.outcome?.id ?? ""), "next": .text($0.next)]) }
                    #expect(found ?? .null == expected, name)
                }
                if let expected = step["funding"] {
                    let found = project.funding.map { row in
                        InvestmentValue.object(["currency": .text(row.currency), "planned": .text(InvestmentAnalysis.text(row.planned)), "reserved": .text(InvestmentAnalysis.text(row.reserved)),
                                                "committed": .text(InvestmentAnalysis.text(row.committed)), "paid": .text(InvestmentAnalysis.text(row.paid))])
                    }
                    #expect(found == expected.array, name)
                }
                if let expected = step["muted"] {
                    #expect(project.current("opinion").filter(project.isMuted).map(\.id) == expected.array.compactMap(\.string), name)
                }
                if let expected = step["outdated"] {
                    #expect(project.current("calculation").filter(project.isOutdated).map(\.id) == expected.array.compactMap(\.string), name)
                }
            }
        }
    }

    @Test func calculationsMatchTheService() throws {
        for sample in try Self.load("calculations")["cases"]?.array ?? [] {
            let result = InvestmentAnalysis.compute(sample["data"] ?? .null) { _ in .problem("missing") }
            #expect(result == sample["result"], Comment(rawValue: sample.text("name")))
        }
    }

    @Test func bundledSourcesMatchContract() throws {
        let file: InvestmentSources.File = try Self.decode(Self.load("sources"))
        #expect(!file.sources.isEmpty && InvestmentSources.file == file)
        for (link, closed) in [("https://www1.hkexnews.hk/a.pdf", true), ("http://HKEX.com.hk:443/x", true), ("https://nothkex.com.hk/", false),
                               ("https://example.com/?u=hkexnews.hk", false), ("", false)] {
            #expect(InvestmentSources.isClosed(link) == closed, Comment(rawValue: link))
        }
    }

    @Test func closedSourcesNeverReachAModel() {
        var project = Self.project()
        project.apply(InvestmentCommit(at: 1, items: [.init(material: InvestmentMaterial(
            id: "hk", owner: "m1", kind: "manual", resource: "hk", digest: "hk", title: "公告", origin: "https://www1.hkexnews.hk/a.pdf",
            added: 1, model: .external, seq: 2))]))
        #expect(project.processing(["hk"]) == .none)
        for link in ["www1.hkexnews.hk/a.pdf", "https://x@www.hkexnews.hk./a", #"https:\\hkexnews.hk"#, "//hkexnews.hk/a", "http://HKEX.com.hk:443/x"] {
            #expect(InvestmentSources.isClosed(link), "\(link)")
        }
        for link in ["https://hkexnews.hk.example.com/", "example.com/a@hkexnews.hk", "https://example.com/?u=hkexnews.hk", ""] {
            #expect(!InvestmentSources.isClosed(link), "\(link)")
        }
    }

    @Test func aWithdrawalHoldsInEitherOrder() {
        func item(seq: Int, withdrawn: Int = 0, export: Bool = false) -> InvestmentCommit {
            .init(at: seq, items: [.init(material: InvestmentMaterial(
                id: "a", owner: "m1", kind: "document", resource: "a", digest: "a", title: "公告", added: 1, model: .local,
                export: export, withdrawn: withdrawn, seq: seq))])
        }
        // Another device changed the permission before it saw the withdrawal, and its number is higher.
        let added = item(seq: 2), withdrawal = item(seq: 3, withdrawn: 50), permission = item(seq: 4, export: true)
        for order in [[added, withdrawal, permission], [added, permission, withdrawal]] {
            var project = Self.project()
            for commit in order { project.apply(commit) }
            #expect(project.materials["a"]?.withdrawn == 50)
            #expect(project.materials["a"]?.export == false && project.seq == 4)
        }
        var project = Self.project()
        for commit in [added, permission] { project.apply(commit) }
        #expect(project.materials["a"]?.export == true)
    }

    @Test func linksIgnoreTrackingTags() throws {
        for pair in try Self.load("links")["links"]?.array ?? [] {
            #expect(InvestmentProject.canonicalLink(pair.array[0].string ?? "") == pair.array[1].string)
        }
    }

    @Test func pastShowsOnlyWhatWasKnown() throws {
        var project = Self.project()
        func add(_ id: String, at: Int, published: String) {
            project.apply(InvestmentCommit(at: at, items: [.init(material: InvestmentMaterial(
                id: id, owner: "m1", kind: "manual", resource: id, digest: id, title: id, published: published, added: at,
                model: .local, seq: project.seq + 1))]))
        }
        func write(_ change: InvestmentChange, at: Int) throws {
            let records = try project.stage([change], author: "m1", members: ["m1"], now: at) { _ in nil }
            project.apply(InvestmentCommit(at: at, items: records.map { .init(record: $0) }))
        }
        let thesis: InvestmentValue = ["statement": "海外收入持续增长", "status": "pending", "owner": "m1", "reason": "首次记录"]
        let day = 86_400
        add("early", at: 10 * day, published: "1970-01-05")
        try write(InvestmentChange("thesis", "t1", thesis), at: 10 * day)
        try write(InvestmentChange("thesis", "t1", base: 1, thesis.setting("status", "supported")), at: 40 * day)
        add("backfilled", at: 41 * day, published: "1970-01-08")
        add("later", at: 42 * day, published: "1970-02-11")
        let past = project.past(at: 20 * day)
        #expect(past.project.record("thesis", "t1")?.rev == 1)
        #expect(past.project.materials.keys.sorted() == ["early"])
        #expect(past.late.map(\.id) == ["backfilled"])
    }

    @Test func passagesKeepTheContextOfAQuote() throws {
        for sample in try Self.load("scenarios")["passages"]?.array ?? [] {
            let text = (sample["text"]?.array ?? []).map { String(repeating: $0.text("text"), count: $0["times"]?.integer ?? 1) }.joined()
            let found = InvestmentText(body: text).passage(sample["position"] ?? .null)
            let shown: InvestmentValue = found.map { [.int($0.unicodeScalars.count), .text(String($0.prefix(4))), .text(String($0.suffix(4)))] } ?? .null
            #expect(shown == sample["passage"] ?? .null, Comment(rawValue: sample.text("name")))
        }
    }

    @Test func aFigureTheServiceLocksStaysHidden() throws {
        var project = Self.project("enterprise")
        project.apply(InvestmentCommit(at: 1, items: [
            .init(record: .init(type: "metric", id: "gm", rev: 1, at: 1, author: "m1", seq: 1, data: ["name": "毛利率", "unit": "%", "scope": "consolidated", "span": "single"])),
            .init(record: .init(type: "observation", id: "o1", rev: 1, at: 1, author: "m1", seq: 2, data: [
                "metric": "gm", "kind": "actual", "value": "38", "confirmed": true, "period": ["type": "quarter", "year": 2026, "n": 3, "end": "2026-09-30"]])),
            .init(record: .init(type: "condition", id: "c1", rev: 1, at: 1, author: "m2", seq: 3, data: [
                "text": "毛利率低于 40%", "kind": "metric", "rule": ["metric": "gm", "op": "lt", "threshold": "40", "period": "quarter", "periods": 1]])),
        ]))
        let condition = try #require(project.record("condition", "c1")), figure = try #require(project.record("observation", "o1"))
        #expect(project.evaluate(condition).outcome == .triggered && !project.isLocked(figure))
        project.told = InvestmentTold(rounds: [:], unseen: ["c1": ["o1"]])
        #expect(project.evaluate(condition).window.map(\.state) == [.restricted] && project.evaluate(condition).window.first?.value == nil)
        project.told = InvestmentTold(rounds: [:], locked: ["o1"])
        #expect(project.isLocked(figure) && project.evaluate(condition).window.map(\.state) == [.withdrawn])
        // A valuation arrives without its result when this person may not see a figure in it. It isn't out of date.
        let valuation = InvestmentRecord(type: "calculation", id: "v1", rev: 1, at: 1, author: "m1", seq: 4, data: ["name": "估值", "method": "cashflow"])
        #expect(project.isSealed(valuation) && !project.isOutdated(valuation))
    }

    @Test func twoDevicesKeepBothVersions() throws {
        var project = Self.project()
        let thesis: InvestmentValue = ["statement": "甲", "status": "pending", "owner": "m1", "reason": "x"]
        func record(_ text: String, rev: Int) -> InvestmentCommit {
            InvestmentCommit(at: 5, items: [.init(record: InvestmentRecord(
                type: "thesis", id: "t1", rev: rev, at: 5, author: "m1", seq: rev + 1, data: thesis.setting("statement", .text(text))))])
        }
        let first = record("甲", rev: 1)
        project.apply(first)
        project.apply(first)
        #expect(project.conflicts.isEmpty)
        project.apply(record("乙", rev: 1))
        #expect(project.conflicts.first?.versions.map { $0.text("statement") } == ["甲", "乙"])
        project.apply(record("乙", rev: 2))
        #expect(project.conflicts.isEmpty)
    }

    @Test func recordsSurviveEncoding() throws {
        let deleted = InvestmentRecord(type: "thesis", id: "t1", rev: 2, at: 1, author: "m1", seq: 3, data: nil)
        let future: InvestmentValue = ["statement": "甲", "weight": .number(0.5), "nested": ["a": [1, true, .null]]]
        let kept = InvestmentRecord(type: "round", id: "r1", rev: 1, at: 1, author: "m1", seq: 4, data: future)
        let commit = InvestmentCommit(at: 1, items: [.init(record: deleted), .init(record: kept)])
        #expect(try JSONDecoder().decode(InvestmentCommit.self, from: JSONEncoder().encode(commit)) == commit)
    }

    @Test func dueItemsComeBackAfterTheComputerWasOff() throws {
        var project = Self.project()
        let records = try project.stage([
            InvestmentChange("thesis", "t1", ["statement": "甲", "status": "pending", "owner": "m1", "nextReview": "2026-12-20"]),
            InvestmentChange("task", "k1", ["question": "乙", "owner": "m1", "blocking": false, "state": "open", "due": "2026-12-24"]),
            InvestmentChange("event", "v1", ["title": "丙", "date": "2026-12-19", "status": "cancelled"])
        ], author: "m1", members: ["m1"], now: 10) { _ in nil }
        project.apply(InvestmentCommit(at: 10, items: records.map { .init(record: $0) }))
        #expect(project.due(on: "2026-12-19", viewer: "m1").isEmpty)
        #expect(project.due(on: "2026-12-23", viewer: "m1").map(\.record.id) == ["t1"])
        #expect(project.upcoming(after: "2026-12-23").map(\.record.id) == ["k1"])
    }
}
