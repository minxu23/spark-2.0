import Foundation
import Testing
@testable import SparkMac

/// All libraries here are made by the tests, and a temporary folder stands in for the Trash.
struct DataCleanupTests {
    private let later = Date().addingTimeInterval(3 * 86_400)

    private func library(_ files: [String: String]) throws -> LibraryLocation {
        let root = try WorkflowTests().root()
        for (path, text) in files {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        return try LibraryLocation(root)
    }

    private func bin() throws -> @Sendable (URL) throws -> Void {
        let folder = try WorkflowTests().root()
        return { try FileManager.default.moveItem(at: $0, to: folder.appendingPathComponent(UUID().uuidString)) }
    }

    @Test func namesAreFoundHoweverTheyAreWritten() {
        let name = DataCleanup.key("图 & 样例(1).PNG")
        let search = DataCleanup.Names([name])
        func hit(_ text: String) -> Bool { search.count(in: Array(text.utf8))[name] != nil }
        #expect(hit("![](attachments/图 & 样例(1).png)"))
        #expect(hit("![](attachments/%E5%9B%BE%20%26%20%E6%A0%B7%E4%BE%8B%281%29.png)"))
        #expect(hit("%25E5%259B%25BE%2520%2526%2520%25E6%25A0%25B7%25E4%25BE%258B(1).png"))
        #expect(hit("<img src=\"图 &amp; 样例&#40;1&#x29;.png\">"))
        #expect(hit(#"{"file":"\u56fe & \u6837\u4f8b(1).png"}"#))
        #expect(hit(#"图 & 样例\(1\).png"#))
        #expect(hit("前文图 & 样例(1).Png后文"))
        #expect(!hit("图 & 样例(2).png"))
        #expect(!hit("图 & 样例(1).pn"))
        let accent = DataCleanup.Names([DataCleanup.key("cafe\u{301}.jpg")])
        #expect(accent.count(in: Array("caf\u{E9}.jpg".utf8)).count == 1)
    }

    @Test func onlyPicturesThatNothingNamesAreCertain() async throws {
        let location = try library([
            "Spark/剪藏/甲.md": "![](attachments/used.png)\n[[wiki.png]]\n<img src='attachments/html.png'>\n`attachments/code.png`",
            "Spark/剪藏/.edits.json": #"{"deleted":["held.png"]}"#,
            "Spark/废纸篓/旧.md": "trashed.png",
            "其他/别处.md": "outside.png",
            "Spark/剪藏/attachments/used.png": "1", "Spark/剪藏/attachments/wiki.png": "2", "Spark/剪藏/attachments/html.png": "3",
            "Spark/剪藏/attachments/code.png": "4", "Spark/剪藏/attachments/held.png": "5", "Spark/剪藏/attachments/trashed.png": "6",
            "Spark/剪藏/attachments/outside.png": "7", "Spark/剪藏/attachments/free.png": "8", "Spark/剪藏/attachments/paper.pdf": "9",
            "Spark/剪藏/loose.png": "10", "Spark/保险箱/attachments/secret.png": "11", "其他/attachments/foreign.png": "12",
        ])
        let scan = try await DataCleanup.scan(location, now: later)
        #expect(scan.unused.map(\.name) == ["free.png"])
        #expect(scan.unsure.map(\.picture.name) == ["code.png", "held.png", "outside.png", "trashed.png"])
        #expect(scan.unsure.allSatisfy { $0.doubt == .mentioned && !$0.places.isEmpty })
        #expect(!scan.all.contains { $0.contains("保险箱") || $0.hasPrefix("其他") || $0.hasSuffix("loose.png") })

        let today = try await DataCleanup.scan(location)
        #expect(today.unused.isEmpty)
        #expect(today.unsure.first { $0.picture.name == "free.png" }?.doubt == .recent)
        let kept = try await DataCleanup.scan(location, kept: ["Spark/剪藏/attachments/free.png": scan.unused[0].digest], now: later)
        #expect(kept.unused.isEmpty)

        try Data([0xC4, 0xE3, 0xFF]).write(to: location.folder.appendingPathComponent("Spark/剪藏/乱码.md"))
        let blind = try await DataCleanup.scan(location, now: later)
        #expect(blind.unused.isEmpty && blind.unreadable == ["Spark/剪藏/乱码.md"])
        #expect(blind.unsure.first { $0.picture.name == "free.png" }?.doubt == .incomplete)
    }

    @Test func movesOnlyWhatIsStillUnused() async throws {
        let location = try library([
            "Spark/剪藏/甲.md": "正文", "Spark/剪藏/attachments/a.png": "a", "Spark/剪藏/attachments/b.png": "b",
            "Spark/剪藏/attachments/c.png": "c", "Spark/剪藏/attachments/d.png": "d",
        ])
        let scan = try await DataCleanup.scan(location, now: later)
        #expect(scan.unused.count == 4)
        try Data("![](attachments/b.png)".utf8).write(to: location.folder.appendingPathComponent("Spark/剪藏/乙.md"))
        try Data("changed".utf8).write(to: location.folder.appendingPathComponent("Spark/剪藏/attachments/c.png"))
        let report = try await DataCleanup.clean(location, seen: scan, pictures: Set(scan.unused.map(\.path)).subtracting(["Spark/剪藏/attachments/d.png"]),
                                                 copies: [], now: later, permits: { true }, trash: bin())
        #expect(report.moved.map(\.path) == ["Spark/剪藏/attachments/a.png"])
        #expect(Set(report.skipped.map(\.path)) == ["Spark/剪藏/attachments/b.png", "Spark/剪藏/attachments/c.png"])
        let left = try FileManager.default.contentsOfDirectory(atPath: location.folder.appendingPathComponent("Spark/剪藏/attachments").path)
        #expect(Set(left) == ["b.png", "c.png", "d.png"])
        let refused = try await DataCleanup.clean(location, seen: scan, pictures: ["Spark/剪藏/attachments/d.png"], copies: [], now: later,
                                                  permits: { false }, trash: bin())
        #expect(refused.moved.isEmpty)
    }

    @Test func equalPicturesOfOneFolderBecomeOne() async throws {
        let location = try library([
            "Spark/剪藏/甲.md": "![](attachments/图%201.png)\n\n![](<attachments/two.png>)\n",
            "Spark/剪藏/乙.md": "![](attachments/图%201.png)\n",
            "Spark/论文/丙.md": "![](attachments/far.png)\n",
            "Spark/剪藏/丁.md": "![](attachments/fixed.png)\n\n`fixed.png`\n",
            "Spark/剪藏/attachments/图 1.png": "same", "Spark/剪藏/attachments/two.png": "same",
            "Spark/剪藏/attachments/fixed.png": "same", "Spark/论文/attachments/far.png": "same",
        ])
        let scan = try await DataCleanup.scan(location, now: later)
        let group = try #require(scan.copies.first)
        #expect(scan.copies.count == 1 && scan.unused.isEmpty)
        // The one that code also names cannot be replaced, so it stays.
        #expect(group.kept.name == "fixed.png" && Set(group.others.map(\.name)) == ["图 1.png", "two.png"])
        let report = try await DataCleanup.clean(location, seen: scan, pictures: [], copies: [group.id], now: later, permits: { true }, trash: bin())
        #expect(report.moved.count == 2 && report.rewritten == 2 && report.skipped.isEmpty)
        #expect(try LibraryWriter.latest(location, path: "Spark/剪藏/甲.md") == "![](attachments/fixed.png)\n\n![](<attachments/fixed.png>)\n")
        #expect(try LibraryWriter.latest(location, path: "Spark/论文/丙.md") == "![](attachments/far.png)\n")
        #expect(try await DataCleanup.scan(location, now: later).unused.isEmpty)
    }

    @Test func mergedLinksMeanTheKeptPictureAndStoppingIsReported() async throws {
        let location = try library([
            "Spark/剪藏/甲.md": "![](two.png)\n",
            "Spark/剪藏/乙.md": "![](attachments/image.png)\n![](attachments/image.png)\n",
            "Spark/论文/丙.md": "![](attachments/image.png)\n",
            "Spark/剪藏/attachments/two.png": "same", "Spark/剪藏/attachments/image.png": "same", "Spark/论文/attachments/image.png": "other",
        ])
        let scan = try await DataCleanup.scan(location, now: later), bin = try bin(), later = later
        let group = try #require(scan.copies.first)
        #expect(group.kept.path == "Spark/剪藏/attachments/image.png")
        let report = try await Task {
            try await DataCleanup.clean(location, seen: scan, pictures: [], copies: [group.id], now: later,
                                        permits: { withUnsafeCurrentTask { $0?.cancel() }; return true }, trash: bin)
        }.value
        #expect(report.rewritten == 1 && report.moved.isEmpty && report.skipped.map(\.path) == ["Spark/剪藏/attachments/two.png"])
        #expect(try LibraryWriter.latest(location, path: "Spark/剪藏/甲.md") == "![](attachments/image.png)\n")
    }

    @Test func historyIsKeptForEachLibrary() throws {
        let defaults = try #require(UserDefaults(suiteName: testSuite("Cleanup-\(UUID())")))
        let first = CleanupHistory(try library([:]), defaults: defaults), second = CleanupHistory(try library([:]), defaults: defaults)
        first.reports = (0..<40).map { _ in CleanupReport(date: .now, moved: [.init(path: "a", bytes: 2)]) }
        first.kept = ["a": "b"]
        #expect(first.reports.count == 30 && first.reports[0].bytes == 2)
        #expect(second.reports.isEmpty && second.kept.isEmpty)
    }
}
