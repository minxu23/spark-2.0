import Foundation
import SparkCore
import Testing
@testable import SparkMac

/// What a holding was thought to be worth, and the cash it returned. Kept on this Mac only.
@Suite(.serialized)
@MainActor
struct InvestmentWorthTests {
    private static let path = "Spark/研究项目/估价记录.jsonl"

    private static func store(_ root: LibraryLocation) async throws -> InvestmentStore {
        let store = InvestmentStore()
        store.attach(try await LocalLibrary.load(LocalLibrary.scan(root)))
        await store.loadPortfolio()
        return store
    }

    private static func portfolio(_ names: String...) -> InvestmentPortfolio {
        var result = InvestmentPortfolio()
        result.holdings = names.enumerated().map { .init(id: "h\($0.offset + 1)", name: $0.element, currency: "CNY", quantity: "1", cost: "10") }
        return result
    }

    private static func worth(_ items: (date: String, value: String, currency: String, method: String)...) -> InvestmentWorth {
        var result = InvestmentWorth()
        result.valuations = items.enumerated().map { .init(id: "v\($0.offset + 1)", date: $0.element.date, value: $0.element.value, currency: $0.element.currency, method: $0.element.method) }
        return result
    }

    // MARK: Rules

    @Test func ninetyDaysAreNotOldYet() {
        func old(_ day: String, _ today: String) -> Bool { InvestmentWorth.isOld(.init(id: "v", date: day, value: "1", currency: "CNY"), on: today) }
        #expect(!old("2026-01-01", "2026-04-01") && old("2026-01-01", "2026-04-02"))
        // Across a leap day, and across a change of the clock.
        #expect(!old("2028-02-01", "2028-05-01") && old("2028-02-01", "2028-05-02"))
        #expect(!old("2026-04-01", "2026-04-01"))
    }

    @Test func onlyTheSameMethodAndCurrencyAreCompared() throws {
        let items = Self.worth(("2026-03-31", "1000.1", "CNY", "round"), ("2025-12-31", "900", "CNY", "cost"), ("2026-06-30", "1200.3", "CNY", "round"), ("2026-06-30", "150", "USD", "round"), ("2026-07-31", "150", "USD", "round"))
        #expect(items.ordered.map(\.id) == ["v5", "v4", "v3", "v1", "v2"] && items.latest?.id == "v5")
        #expect(items.comparison("v2") == .first && items.comparison("v1") == .method && items.comparison("v4") == .currency)
        #expect(try items.comparison("v3") == .difference(#require(Decimal(string: "200.2")), since: "2026-03-31"))
        func says(_ index: Int) -> String? { items.compared(items.valuations[index]) }
        #expect(says(0) == "换了估价方法，不比较" && says(2) == "比 2026-03-31 多 200.2 CNY" && says(3) == "和上一次的币种不同，不比较" && says(4)?.contains("没有变化") == true && says(1) == nil)
        #expect(items.remaining == "未收回 150 USD（2026-07-31，最近一轮价格）")
    }

    @Test func returnedCashIsAddedUpPerCurrencyAndNeverToTheValue() throws {
        var items = Self.worth(("2026-06-30", "100", "CNY", "market"))
        items.proceeds = [.init(id: "c1", date: "2026-01-01", amount: "999999999999999.9999", currency: "CNY"), .init(id: "c2", date: "2026-02-01", amount: "0.0001", currency: "CNY"),
                          .init(id: "c3", date: "2026-03-01", amount: "0.1", currency: "USD"), .init(id: "c4", date: "2026-03-01", amount: "0.2", currency: "USD")]
        #expect(items.received == "已收回 1,000,000,000,000,000 CNY，0.3 USD" && items.remaining == "未收回 100 CNY（2026-06-30，市场价格）")
        #expect(items.returned.map(\.id) == ["c4", "c3", "c2", "c1"])
    }

    @Test func amountsAndDaysAreChecked() {
        let today = "2026-12-25"
        func problem(_ date: String, _ value: String) -> [String?] {
            [InvestmentWorthSheet.cleaned(.valuation(.init(id: "v", date: date, value: value, currency: "CNY")), on: today).problem,
             InvestmentWorthSheet.cleaned(.proceeds(.init(id: "c", date: date, amount: value, currency: "CNY")), on: today).problem]
        }
        #expect(problem(today, "0") == [nil, nil] && problem(today, "1,200，000 .5") == [nil, nil])
        #expect(problem("2026-12-26", "1") == ["日期", "日期"] && problem("", "1") == ["日期", "日期"])
        for bad in ["-1", "", "abc", "1e3"] { #expect(problem(today, bad) == ["总价值", "金额"]) }
        guard case .valuation(let item) = InvestmentWorthSheet.cleaned(.valuation(.init(id: "v", date: today, value: "1,200", currency: "CNY", source: " 报告 ")), on: today).draft else { return }
        #expect(item.value == "1200" && item.source == "报告")
    }

    // MARK: The file

    @Test func recordsHaveAFileOfTheirOwn() async throws {
        let root = try InvestmentFilesTests.library(), store = try await Self.store(root), url = root.folder.appendingPathComponent(Self.path)
        defer { try? FileManager.default.removeItem(at: root.folder) }
        // A library without the file reads as before.
        #expect(store.worth.isEmpty && store.worthProblem.isEmpty && !FileManager.default.fileExists(atPath: url.path))
        try await store.save(Self.portfolio("甲", "乙"))
        let holdings = try Data(contentsOf: root.folder.appendingPathComponent("Spark/研究项目/持仓.jsonl")), exposure = store.portfolio.exposure()
        let first = Self.worth(("2026-06-30", "500", "CNY", "round"))
        try await store.save(first, of: "h1", in: store.library)
        #expect(try Data(contentsOf: root.folder.appendingPathComponent("Spark/研究项目/持仓.jsonl")) == holdings && store.portfolio.exposure() == exposure)
        #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int == 0o600)
        #expect(try await Self.store(root).worth == ["h1": first])
        let listed = try InvestmentFiles(root, prefix: "Spark/").list()
        #expect(listed.folders.isEmpty && listed.unreadable.isEmpty)

        // An older Mac writes the holdings again. The records stay.
        try InvestmentFiles(root, prefix: "Spark/").save(Self.portfolio("甲", "乙", "丙"), expected: store.portfolio, at: 1)
        #expect(try await Self.store(root).worth == ["h1": first])
        // The currency of the holding changes. What was written keeps its own.
        let again = try await Self.store(root)
        var next = again.portfolio
        next.holdings[0].currency = "USD"
        try await again.save(next)
        #expect(again.worth["h1"]?.latest?.currency == "CNY")
        // Saved by another window in the meantime.
        await #expect(throws: LibraryWriter.Failure.self) {
            try await store.save(Self.worth(("2026-07-01", "1", "CNY", "cost")), of: "h2", in: store.library)
            try await again.save(InvestmentWorth(), of: "h1", in: again.library)
        }
        #expect(try await Self.store(root).worth["h1"] == first)
    }

    @Test func aDamagedFileIsReportedAndLeftAlone() async throws {
        let root = try InvestmentFilesTests.library(), url = root.folder.appendingPathComponent(Self.path)
        defer { try? FileManager.default.removeItem(at: root.folder) }
        var store = try await Self.store(root)
        try await store.save(Self.portfolio("甲"))
        for broken in ["不是记录\n", #"{"version":2,"at":5,"holdings":{}}"# + "\n"] {
            try Data(broken.utf8).write(to: url)
            store = try await Self.store(root)
            #expect(store.worthProblem.contains("估价记录") && store.portfolioProblem.isEmpty && store.portfolio.holdings.count == 1)
            await #expect(throws: (any Error).self) { try await store.save(Self.worth(("2026-06-30", "5", "CNY", "cost")), of: "h1", in: store.library) }
            // Deleting the holding would leave records behind that nobody sees.
            await #expect(throws: LibraryWriter.Failure.self) { try await store.remove(store.portfolio.holdings[0], in: store.library) }
            #expect(try String(contentsOf: url, encoding: .utf8) == broken && InvestmentFiles(root, prefix: "Spark/").portfolio()?.holdings.count == 1)
        }
        // A line that was cut off loses nothing before it.
        try FileManager.default.removeItem(at: url)
        store = try await Self.store(root)
        let kept = Self.worth(("2026-06-30", "5", "CNY", "cost"))
        try await store.save(kept, of: "h1", in: store.library)
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(#"{"version":1,"at":5,"hold"#.utf8))
        try handle.close()
        #expect(try await Self.store(root).worth == ["h1": kept])
    }

    @Test func recordsGoWithTheirHolding() async throws {
        let root = try InvestmentFilesTests.library(), store = try await Self.store(root), url = root.folder.appendingPathComponent(Self.path)
        defer { try? FileManager.default.removeItem(at: root.folder) }
        try await store.save(Self.portfolio("甲", "乙"))
        let items = Self.worth(("2026-06-30", "5", "CNY", "cost"))
        for id in ["h1", "h2"] { try await store.save(items, of: id, in: store.library) }
        try await store.remove(store.portfolio.holdings[0], in: store.library)
        #expect(store.portfolio.holdings.map(\.id) == ["h2"] && store.worth.keys.sorted() == ["h2"])
        #expect(try await Self.store(root).worth.keys.sorted() == ["h2"])

        // The second file can't be written. Then the holding stays as well.
        try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: url.path)
        do { try await store.remove(store.portfolio.holdings[0], in: store.library); Issue.record("应当报告") } catch {
            #expect(error.localizedDescription.contains("没有删除"))
        }
        let reopened = try await Self.store(root)
        #expect(store.portfolio.holdings.map(\.id) == ["h2"] && store.worth == ["h2": items])
        #expect(reopened.portfolio.holdings.map(\.id) == ["h2"] && reopened.worth == ["h2": items])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)

        // Another library is opened while it is being deleted.
        let elsewhere = try InvestmentFilesTests.library(), library = store.library, holding = store.portfolio.holdings[0]
        defer { try? FileManager.default.removeItem(at: elsewhere.folder) }
        let other = try await LocalLibrary.load(LocalLibrary.scan(elsewhere))
        let deleting = Task { try await store.remove(holding, in: library) }
        await Task.yield()
        store.attach(other)
        try await deleting.value
        let files = InvestmentFiles(root, prefix: "Spark/")
        #expect(try files.portfolio()?.holdings.isEmpty == true && files.worth()?.isEmpty == true)
        #expect(try InvestmentFiles(elsewhere, prefix: "Spark/").portfolio() == nil && store.portfolio.holdings.isEmpty)
    }

    /// The same ids in both, as in a library that was restored from a backup.
    @Test func nothingMovesToAnotherLibrary() async throws {
        let first = try InvestmentFilesTests.library(), second = try InvestmentFilesTests.library()
        defer { for root in [first, second] { try? FileManager.default.removeItem(at: root.folder) } }
        let a = Self.worth(("2026-06-30", "1", "CNY", "cost")), b = Self.worth(("2026-06-30", "2", "CNY", "cost")), c = Self.worth(("2026-06-30", "3", "CNY", "cost"))
        for (root, items) in [(first, a), (second, b)] {
            let store = try await Self.store(root)
            try await store.save(Self.portfolio("甲"))
            try await store.save(items, of: "h1", in: store.library)
        }
        let other = try await LocalLibrary.load(LocalLibrary.scan(second))
        func files(_ root: LibraryLocation) -> InvestmentFiles { .init(root, prefix: "Spark/") }

        // A form that was open while the library changed.
        var store = try await Self.store(first)
        let opened = store.library, holding = store.portfolio.holdings[0]
        store.attach(other)
        #expect(store.worth.isEmpty && store.portfolio.holdings.isEmpty)
        await store.loadPortfolio()
        await #expect(throws: LibraryWriter.Failure.self) { try await store.save(c, of: "h1", in: opened) }
        await #expect(throws: LibraryWriter.Failure.self) { try await store.save(Self.portfolio("甲", "乙"), in: opened) }
        await #expect(throws: LibraryWriter.Failure.self) { try await store.remove(holding, in: opened) }
        #expect(try files(second).worth() == ["h1": b] && files(second).portfolio() == Self.portfolio("甲"))

        // The library changes while something is being written, and while it is being read.
        store = try await Self.store(first)
        let writing = store
        let task = Task { try await writing.save(c, of: "h1", in: opened) }
        await Task.yield()
        store.attach(other)
        try await task.value
        #expect(store.worth.isEmpty)
        #expect(try files(first).worth() == ["h1": c] && files(second).worth() == ["h1": b])
        await store.loadPortfolio()
        #expect(store.worth == ["h1": b])

        store = try await Self.store(first)
        try Data("坏".utf8).write(to: first.folder.appendingPathComponent(Self.path))
        let reading = store, load = Task { await reading.loadPortfolio() }
        await Task.yield()
        store.attach(other)
        await load.value
        #expect(store.worthProblem.isEmpty && !store.portfolioLoaded)
    }

    @Test func backupsKeepTheRecordsAndExportsLeaveThemOut() async throws {
        let root = try InvestmentFilesTests.library(), store = try await Self.store(root)
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("SparkWorth-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        defer { for url in [root.folder, out] { try? FileManager.default.removeItem(at: url) } }
        try await store.save(Self.portfolio("甲"))
        try await store.save(Self.worth(("2026-06-30", "5", "CNY", "cost")), of: "h1", in: store.library)
        #expect(InvestmentFiles.owns(Self.path, prefix: "Spark/"))
        #expect(try await LocalLibrary.scan(root).projects[Self.path] != nil)
        #expect(try await !LibraryExport.preview(root).entries.map(\.path).contains(Self.path))
        // Asked for, they are really written.
        let preview = try await LibraryExport.preview(root, holdings: true)
        #expect(preview.entries.map(\.path).contains(Self.path))
        let zip = try await LibraryExport.write(preview, to: LibraryLocation(out), filename: "资料.zip")
        #expect(FileManager.default.fileExists(atPath: zip.path))
        let copy = try await LibraryBackup.transfer(from: root, to: out, state: Data(), copyID: UUID()).0
        #expect(try Data(contentsOf: copy.folder.appendingPathComponent(Self.path)) == Data(contentsOf: root.folder.appendingPathComponent(Self.path)))
    }
}
