import AppKit
import Foundation
import SparkCore
import SwiftUI
import Testing
@testable import SparkMac

@Suite(.serialized)
@MainActor
struct InvestmentIntakeTests {
    @MainActor private struct Fixture {
        let root: LibraryLocation
        let workspace: Workspace
        let chosen: URL
        let suite: String
        var store: InvestmentStore { workspace.research }

        init() async throws {
            root = try InvestmentFilesTests.library()
            suite = "Spark.Intake." + UUID().uuidString
            let library = try await LocalLibrary.load(LocalLibrary.scan(root))
            workspace = Workspace(local: library, defaults: try #require(UserDefaults(suiteName: testSuite(suite))))
            chosen = FileManager.default.temporaryDirectory.appendingPathComponent("SparkIntake-" + UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: chosen, withIntermediateDirectories: true)
        }
        func close() {
            UserDefaults.standard.removePersistentDomain(forName: testSuite(suite))
            try? FileManager.default.removeItem(at: root.folder)
            try? FileManager.default.removeItem(at: chosen)
        }
        func put(_ path: String, _ data: Data) throws {
            let url = chosen.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        func put(_ path: String, _ text: String) throws { try put(path, Data(text.utf8)) }
        func project(_ name: String = "云川半导体") async throws -> String {
            try await store.create(kind: "security", data: ["name": .text(name), "timezone": "Asia/Shanghai"])
        }
    }

    private static func pdf(_ pages: [String]) -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 400, height: 400)
        let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
        for page in pages {
            context.beginPDFPage(nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            NSAttributedString(string: page, attributes: [.font: NSFont.systemFont(ofSize: 14)]).draw(at: CGPoint(x: 30, y: 300))
            NSGraphicsContext.restoreGraphicsState()
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    private func item(_ intake: InvestmentIntake, _ name: String) throws -> InvestmentIntake.Item { try #require(intake.items.first { $0.file.name == name }) }

    @Test func everyFormatIsReadAndNothingOutsideTheFolder() async throws {
        let f = try await Fixture()
        defer { f.close() }
        let rich = NSAttributedString(string: "第一段\n第二段 38%\n")
        let whole = NSRange(location: 0, length: rich.length)
        try f.put("公告/第三季度报告 2026-10-28.pdf", Self.pdf(["Gross margin 38%", "Second page"]))
        try f.put("研报/深度.docx", rich.data(from: whole, documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML]))
        try f.put("a.rtf", rich.data(from: whole, documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]))
        try f.put("b.md", "---\npublished: 2026-10-01\nurl: https://example.com/a\nnote: 私人备注\n---\n正文")
        try f.put("c.html", "<html><head><title>x</title></head><body><p>一段</p><script>bad()</script><p>二段</p></body></html>")
        let chinese = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        try f.put("d.txt", try #require("旧编码的文字".data(using: chinese)))
        try f.put("空.txt", "")
        try f.put("扫描.pdf", Self.pdf([""]))
        try f.put("坏.pdf", "not a pdf")
        try f.put("表.xlsx", "x")
        try f.put("图.png", "x")
        try f.put("大.txt", String(repeating: "a", count: InvestmentLimits.textBytes + 1))
        try f.put("二进制.txt", Data([0, 1, 2, 0xFF]))
        try f.put(".隐藏.md", "隐藏")
        try f.put("包.app/内部.md", "内部")
        let outside = f.root.folder.appendingPathComponent("Spark/笔记")
        try FileManager.default.createSymbolicLink(at: f.chosen.appendingPathComponent("链接"), withDestinationURL: outside)
        try FileManager.default.createSymbolicLink(at: f.chosen.appendingPathComponent("链接.md"), withDestinationURL: outside.appendingPathComponent("旧笔记.md"))

        let scan = try await InvestmentIntakeReader.scan([f.chosen], today: "2026-12-24")
        var texts: [String: String] = [:], refusals: [String: String] = [:]
        for file in scan.files {
            switch file.content {
            case .material(let text, _, _): texts[file.name] = text.body
            case .refused(let reason): refusals[file.name] = reason
            case .figures: Issue.record("no tables here")
            }
        }
        #expect(Set(texts.keys) == ["第三季度报告 2026-10-28.pdf", "深度.docx", "a.rtf", "b.md", "c.html", "d.txt"])
        #expect(texts["深度.docx"] == "第一段\n\n第二段 38%" && texts["a.rtf"] == texts["深度.docx"])
        #expect(texts["b.md"] == "正文" && texts["c.html"] == "一段\n\n二段" && texts["d.txt"] == "旧编码的文字")
        #expect(InvestmentText(body: texts["第三季度报告 2026-10-28.pdf"] ?? "").pages.count == 2)
        #expect(Set(refusals.keys) == ["空.txt", "扫描.pdf", "坏.pdf", "表.xlsx", "图.png", "大.txt", "二进制.txt"])
        #expect(refusals["表.xlsx"]?.contains("CSV") == true && refusals["扫描.pdf"]?.contains("文字层") == true)
        let note = try #require(scan.files.first { $0.name == "b.md" })
        #expect(note.published == "2026-10-01" && note.origin == "https://example.com/a")
        #expect(scan.notes.contains { $0.contains("2 个链接") } && scan.notes.contains { $0.contains("1 个应用或文件包") })
    }

    @Test func foldersWithTheSameNameAreNotMixedUp() async throws {
        let f = try await Fixture()
        defer { f.close() }
        try f.put("甲/2025/年报.txt", "第一份")
        try f.put("乙/2025/年报.txt", "第二份")
        try f.put("乙/2025/不要.txt", "第三份")
        let id = try await f.project(), intake = InvestmentIntake(store: f.store, project: id)
        await intake.load([f.chosen.appendingPathComponent("甲/2025"), f.chosen.appendingPathComponent("乙/2025")])
        #expect(Set(intake.items.map(\.id)).count == 3)
        intake.choose([try item(intake, "不要.txt").id], false)
        await intake.run()
        #expect(f.store.entry(id)?.project.availableMaterials.count == 2 && intake.items.count { $0.outcome?.isStored == true } == 2)
    }

    @Test func textAboveARuleAndOldEncodingsAreKept() async throws {
        let f = try await Fixture()
        defer { f.close() }
        try f.put("a.md", "---\n公司概况：第一段\n---\n第二段")
        let big5 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.big5.rawValue)))
        try f.put("b.html", try #require("<html><head><meta charset=\"big5\"></head><body><p>營業收入</p></body></html>".data(using: big5)))
        let files = try await InvestmentIntakeReader.scan([f.chosen], today: "2026-12-24").files
        #expect(files.map(\.head) == ["---\n公司概况：第一段\n---\n第二段", "營業收入"])
    }

    @Test func aDownloadFromAClosedSiteNeverGoesToAModel() async throws {
        let f = try await Fixture()
        defer { f.close() }
        try f.put("公告.txt", "正文")
        let from = try PropertyListSerialization.data(fromPropertyList: ["https://www1.hkexnews.hk/a.pdf?session=secret"], format: .binary, options: 0)
        let path = f.chosen.appendingPathComponent("公告.txt").path
        #expect(from.withUnsafeBytes { setxattr(path, "com.apple.metadata:kMDItemWhereFroms", $0.baseAddress, from.count, 0, 0) } == 0)
        let id = try await f.project(), intake = InvestmentIntake(store: f.store, project: id)
        await intake.load([f.chosen])
        intake.model = .external
        await intake.run()
        let material = try #require(f.store.entry(id)?.project.availableMaterials.first)
        #expect(material.origin == "https://www1.hkexnews.hk/a.pdf" && material.model == .none)
    }

    @Test func filesAreSortedStoredAndNotStoredTwice() async throws {
        let f = try await Fixture()
        defer { f.close() }
        try f.put("公告/第三季度公告 2026-10-28.md", "单季毛利率为 38%。")
        try f.put("访谈/客户.txt", "客户说……")
        try f.put("副本.txt", "客户说……")
        try f.put("其他.txt", "没有线索")
        try f.put("数值.csv", InvestmentTable.template + "毛利率,%,,2026Q3,实际,38,,,\n毛利率,%,,2026Q9,实际,38,,,\n")
        let id = try await f.project(), intake = InvestmentIntake(store: f.store, project: id)
        await intake.load([f.chosen])
        #expect(intake.phase == .ready && f.store.entry(id)?.project.availableMaterials.isEmpty == true)
        #expect(try item(intake, "客户.txt").category == "interview" && item(intake, "其他.txt").category == "other")
        let plan = intake.plan()
        #expect(plan.selected.count == 4 && plan.duplicates.count == 1 && plan.figures[id]?.added == 1)
        intake.sort([try item(intake, "其他.txt").id], as: "technical")
        await intake.run()
        #expect(intake.phase == .finished && intake.interruption.isEmpty)
        let entry = try #require(f.store.entry(id)), found = Dictionary(uniqueKeysWithValues: entry.project.availableMaterials.map { ($0.title, $0) })
        #expect(found.count == 3 && found["其他"]?.category == "technical")
        let notice = try #require(found["第三季度公告 2026-10-28"])
        #expect(notice.category == "disclosure" && notice.published == "2026-10-28" && notice.model == .external && !notice.export)
        #expect(await f.store.original(of: notice, project: id, in: f.workspace) == .file)
        #expect(entry.project.current("observation").map { $0.data?["confirmed"]?.flag } == [false])
        let table = try item(intake, "数值.csv")
        #expect(table.outcome == .stored("新增 1 个数值，1 处没有导入") && table.left.count == 1 && table.left[0].contains("2026Q9"))

        // The category can be changed later, and it survives reading the library again.
        try await f.store.sort(id, notice, as: "news")
        await f.store.load()
        #expect(f.store.entry(id)?.project.materials[notice.id]?.category == "news" && f.store.entry(id)?.project.materials[notice.id]?.model == .external)

        let again = InvestmentIntake(store: f.store, project: id)
        await again.load([f.chosen])
        #expect(again.plan().selected.map(\.file.name) == ["数值.csv"] && again.plan().figures[id]?.changes.isEmpty == true)
        await again.run()
        #expect(f.store.entry(id)?.project.availableMaterials.count == 3 && f.store.entry(id)?.project.current("observation").count == 1)
    }

    @Test func stoppingKeepsWhatIsThereAndTheRestCanFollow() async throws {
        let f = try await Fixture()
        defer { f.close() }
        for n in 1...30 { try f.put("\(n).txt", "第 \(n) 份") }
        let id = try await f.project(), intake = InvestmentIntake(store: f.store, project: id)
        await intake.load([f.chosen])
        intake.start()
        while (f.store.entry(id)?.project.availableMaterials.count ?? 0) < 2 { await Task.yield() }
        intake.stop()
        while intake.phase != .finished { try await Task.sleep(for: .milliseconds(5)) }
        let stored = try #require(f.store.entry(id)?.project.availableMaterials.count)
        #expect((2..<30).contains(stored) && !intake.interruption.isEmpty)
        #expect(intake.items.count { $0.outcome != nil } == stored)
        let again = InvestmentIntake(store: f.store, project: id)
        await again.load([f.chosen])
        #expect(again.plan().selected.count == 30 - stored)
        await again.run()
        #expect(f.store.entry(id)?.project.availableMaterials.count == 30)
    }

    @Test func limitsAreSaidBeforeAnythingIsStored() async throws {
        let f = try await Fixture()
        defer { f.close() }
        for n in 1...201 { try f.put("\(n).txt", "第 \(n) 份") }
        let id = try await f.project(), intake = InvestmentIntake(store: f.store, project: id)
        await intake.load([f.chosen])
        #expect(intake.plan().excess.count == 1)
        intake.start()
        #expect(intake.phase == .ready)
        intake.choose([try item(intake, "7.txt").id], false)
        #expect(intake.plan().excess.isEmpty && intake.plan().selected.count == 200)
        #expect(await f.store.textBytes(id) == 0)
    }

    @Test func filesFindTheirProjectAndOthersWait() async throws {
        let f = try await Fixture()
        defer { f.close() }
        let a = try await f.project(), b = try await f.project("示例科技")
        try f.put("云川半导体/年报.txt", "甲")
        try f.put("示例科技访谈.txt", "乙")
        try f.put("不明.txt", "丙")
        let intake = InvestmentIntake(store: f.store, project: nil)
        await intake.load([f.chosen])
        #expect(try item(intake, "年报.txt").project == a && item(intake, "示例科技访谈.txt").project == b && item(intake, "不明.txt").project.isEmpty)
        #expect(intake.plan().needsProject == 1 && intake.plan().selected.count == 2)
        await intake.run()
        #expect(f.store.entry(a)?.project.availableMaterials.map(\.category) == ["disclosure"] && f.store.entry(b)?.project.availableMaterials.count == 1)
        let waiting = try item(intake, "不明.txt")
        #expect(f.store.active.count == 2 && waiting.outcome == .skipped("没有选择项目"))
    }

    @Test func anArchivedProjectTakesNothing() async throws {
        let f = try await Fixture()
        defer { f.close() }
        try f.put("a.txt", "甲")
        let id = try await f.project(), intake = InvestmentIntake(store: f.store, project: id)
        await intake.load([f.chosen])
        try await f.store.save(id, base: #require(f.store.entry(id)).project.info.seq, state: "archived")
        await intake.run()
        #expect(intake.items[0].outcome == .failed("这个项目现在不能修改。"))
        #expect(f.store.entry(id)?.project.availableMaterials.isEmpty == true)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_INVESTMENT_SNAPSHOT"] != nil))
    func capturesTheImport() async throws {
        _ = NSApplication.shared
        let folder = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["SPARK_INVESTMENT_SNAPSHOT"]), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let f = try await Fixture()
        defer { f.close() }
        let id = try await f.project()
        _ = try await f.project("示例科技")
        try f.put("云川半导体/公告/第三季度业绩公告 2026-10-28.md", "单季毛利率为 38%。")
        try f.put("云川半导体/访谈/客户访谈纪要.txt", "客户说……")
        try f.put("示例科技/封装技术白皮书.pdf", Self.pdf(["White paper"]))
        try f.put("一份名字非常长而且没有任何线索所以应该在中间省略而不是把右边的控件挤出去的文件.txt", "没有线索")
        try f.put("副本.txt", "客户说……")
        try f.put("云川半导体/数值.csv", InvestmentTable.template + "毛利率,%,,2026Q3,实际,38,,,\n营业收入,亿元,CNY,2026Q3,实际,12.4,,,\n毛利率,%,,三季度,实际,38,,,\n")
        try f.put("扫描.pdf", Self.pdf([""]))
        try f.put("财务.xlsx", "x")
        let prefs = ReaderPreferences(defaults: nil, selection: .app)
        for project in [id, nil] {
            let name = project == nil ? "多个项目" : "一个项目", intake = InvestmentIntake(store: f.store, project: project), size = CGSize(width: 760, height: 660)
            for dark in [false, true] {
                try await ShelfTests().capture(InvestmentIntakeSheet(intake: intake).environment(prefs), size, folder, "导入-\(name)-开始" + (dark ? "-深色" : ""), dark: dark)
            }
            await intake.load([f.chosen])
            for dark in [false, true] {
                let view = InvestmentIntakeSheet(intake: intake).environment(prefs)
                try await ShelfTests().capture(view, size, folder, "导入-\(name)-预览" + (dark ? "-深色" : ""), dark: dark)
                try await ShelfTests().capture(view.defaultScrollAnchor(.bottom), size, folder, "导入-\(name)-预览末段" + (dark ? "-深色" : ""), dark: dark)
            }
            // The windows above stop their own import when they go away.
            let done = InvestmentIntake(store: f.store, project: project)
            await done.load([f.chosen])
            await done.run()
            for dark in [false, true] {
                try await ShelfTests().capture(InvestmentIntakeSheet(intake: done).environment(prefs), size, folder, "导入-\(name)-结果" + (dark ? "-深色" : ""), dark: dark)
            }
        }
        for tab in [InvestmentTab.overview, .metrics, .judgement] {
            for dark in [false, true] {
                f.store.tabs[id] = tab
                f.workspace.open(project: id, fresh: true)
                try await ShelfTests().capture(WorkspaceView(workspace: f.workspace).environment(prefs), CGSize(width: 1100, height: 900), folder, "导入-页面-\(tab.rawValue)" + (dark ? "-深色" : ""), dark: dark)
            }
        }
    }
}
