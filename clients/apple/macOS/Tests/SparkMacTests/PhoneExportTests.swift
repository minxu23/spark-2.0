import AppKit
import Foundation
import Testing
import SparkMobile
@testable import SparkMac

@MainActor struct PhoneExportTests {
    private let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("SparkPhone-" + UUID().uuidString)

    private func put(_ name: String, _ text: String) throws {
        let url = root.appendingPathComponent("Spark/" + name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private nonisolated static func picture() -> Data {
        let map = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 60, pixelsHigh: 60, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        return map.representation(using: .png, properties: [:])!
    }
    private nonisolated static let web: Subscriptions.Load = { .init(picture(), $0.url!) }
    private nonisolated static let offline: Subscriptions.Load = { _ in throw URLError(.notConnectedToInternet) }

    @Test func foldersOfSparkOneSayWhereATalkBelongs() {
        func place(_ path: String, _ isOverview: Bool = false) -> PhoneCopy.Place? { PhoneExport.place(path, isOverview: isOverview) }
        #expect(place("会议/甲/冷却/speech/012_Talk.md") == .init(source: "甲", track: "冷却", number: 12))
        #expect(place("Spark/会议/甲/speech/003_Talk.md") == .init(source: "甲", number: 3))
        #expect(place("会议/甲/甲.md", true) == .init(source: "甲", role: .overview) && place("会议/甲/甲.md") == .init(source: "甲", role: .index))
        #expect(place("会议/甲/前四个的小结.md", true) == .init(source: "甲", role: .theme) && place("会议/甲/topics/题.md") == .init(source: "甲", role: .theme))
        #expect(place("会议/甲/冷却/冷却.md") == .init(source: "甲", track: "冷却", role: .index))
        #expect(place("会议/甲/旧版产物/甲.md", true) == .init(source: "甲", role: .index) && place("会议/甲/旧版产物/topics/题.md") == .init(source: "甲", role: .theme))
        #expect(place("会议/甲/旧版产物/根目录遗留/speech/001_Talk.md") == .init(source: "甲", number: 1))
        #expect(place("播客/乙/speech/20261003_一期.md") == .init(source: "乙") && place("播客/乙/乙.md") == .init(source: "乙", role: .index))
        #expect(place("播客/乙/20261226_新收录的一期.md") == .init(source: "乙") && place("播客/乙/topics/题.md") == .init(source: "乙", role: .theme))
        #expect(place("剪藏/甲.md") == nil)
    }

    @Test func theMigratedLibrarySaysItselfWhatAFileIs() {
        func place(_ path: String, _ material: String, _ order: Int? = nil) -> PhoneCopy.Place? { PhoneExport.place(path, isOverview: false, material: material, order: order) }
        #expect(place("会议/甲/冷却/一个演讲.md", "技术演讲", 12) == .init(source: "甲", track: "冷却", number: 12))
        #expect(place("会议/甲/一个演讲.md", "会议发言", 3) == .init(source: "甲", number: 3))
        #expect(place("会议/甲/甲 综述.md", "大会综述", 0) == .init(source: "甲", role: .overview))
        #expect(place("会议/甲/冷却/冷却 综述.md", "专题综述") == .init(source: "甲", track: "冷却", role: .index))
        #expect(place("会议/甲/题.md", "专题综述") == .init(source: "甲", role: .theme))
        #expect(place("播客/乙/20261003 一期.md", "访谈与对谈") == .init(source: "乙"))
        #expect(place("播客/乙/乙 综述.md", "节目综述") == .init(source: "乙", role: .overview))
        #expect(place("播客/乙/主题/题.md", "专题综述") == .init(source: "乙", role: .theme))
    }

    @Test func aLibraryOfSparkOneComesToThePhoneWholeAndOnce() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try put("剪藏/甲.md", """
        ---
        title: "甲"
        source: "示例"
        url: "http://example.com/a"
        published: 2026-10-01
        clipped: 2026-10-02
        tags: ["标签一"]
        tldr: "一句话"
        starred: true
        ---

        # 甲

        - 来源：示例
        - 备注：我的备注

        ## 摘要

        一句话

        ## 正文

        第一段有==重要的==[^note-1]话，`a ==b== c` 不算。

        - 条目==一==

        ==甲句====乙句==

        **重要的**又来一次。

        ![图](attachments/0123456789abcdef.png) ![](attachments/fedcba9876543210.png) [另一篇](乙.md) ![](attachments/none.png)

        [![连着](attachments/0123456789abcdef.png)](https://example.com/large)

        [阅读原文](http://example.com/a)

        ## 读后感

        很好。

        [^note-1]: 我的批注
        """)
        try put("剪藏/attachments/0123456789abcdef.png", "图")
        try put("剪藏/大.md", "---\ntitle: \"大\"\n---\n\n# 大\n\n![](attachments/big.png)\n")
        try put("剪藏/attachments/big.png", "")
        let big = try FileHandle(forWritingTo: root.appendingPathComponent("Spark/剪藏/attachments/big.png"))
        try big.truncate(atOffset: UInt64(PhoneExport.largest) + 1)
        try big.close()
        try put("剪藏/.image-sources.json", #"{"images":{"fedcba9876543210.png":"https://example.com/p.png"}}"#)
        try put("播客/节目/.manifest.json", #"{"content_type":"series","entries":{"e1":{"ok":true,"entry":{"id":"e1","title":"一期","url":"https://www.youtube.com/watch?v=abcdefghijk","publish_date":"20261003"},"summary":{"tldr":"节目一句话"},"note_relative_path":"notes/20261003 一期.md","speech_relative_path":"speech/20261003_一期.md","relative_path":"transcripts/20261003_一期.md"}}}"#)
        try put("播客/节目/notes/20261003 一期.md", "---\n链接: \"https://www.youtube.com/watch?v=abcdefghijk\"\n---\n\n# 一期\n\n> 节目一句话\n\n### 要点\n\n内容\n\n---\n[整理稿](<../speech/20261003_一期.md>) · [原链接](https://www.youtube.com/watch?v=abcdefghijk)\n")
        try put("播客/节目/speech/20261003_一期.md", "# 一期\n\n- 说明：由 [原始文字记录](../transcripts/20261003_一期.md) 整理\n\n## 演讲稿\n\n整理后\0的话。\n")
        try put("播客/节目/transcripts/20261003_一期.md", "# 一期\n\n原始的话。\n")
        try put("保险箱/密.md", "# 密\n\n不能出去")

        let target = root.appendingPathComponent("Local")
        let log = Data(#"{"path":"Spark/剪藏/甲.md","at":1790000000}"#.utf8 + [10])
        let list = Data(#"{"subscriptions":[{"name":"源","url":"https://example.com/feed","kind":"track","category":"组"}]}"#.utf8)
        let library = root.appendingPathComponent("Spark")
        let (report, tally) = try await PhoneExport.copy(library, to: target, log: log, subscriptions: list, load: Self.offline)
        #expect((tally.added, tally.known, tally.marks, tally.unplaced, tally.feeds) == (3, 0, 4, 0, 1))
        #expect(report.files == 2 && report.webPictures == 1 && report.missingPictures == 1 && report.tooLarge == 1 && report.read == 1)

        // Beside the folder, a row for each article that says what was written and what did not come along.
        let ledger = root.appendingPathComponent("phone-ledger.json")
        let rows = try JSONDecoder().decode([PhoneExport.Row].self, from: Data(contentsOf: ledger))
        let ids = try FileManager.default.contentsOfDirectory(atPath: target.appendingPathComponent("Documents").path)
        #expect(Set(rows.map(\.id)) == Set(ids) && rows.count == 3 && rows.allSatisfy { !$0.documents.isEmpty && !$0.content.isEmpty })
        let left = rows.flatMap(\.left)
        #expect(Set(left.map { $0.name + " " + $0.why }) == ["none.png missing", "big.png too large"])
        #expect(left.first { $0.name == "big.png" }?.size == PhoneExport.largest + 1)

        let folders = try FileManager.default.contentsOfDirectory(at: target.appendingPathComponent("Documents"), includingPropertiesForKeys: nil)
        let texts = try folders.map { try String(contentsOf: $0.appendingPathComponent("body-1.md"), encoding: .utf8) }
        let clip = try #require(texts.first { $0.contains("第一段") }), episode = try #require(texts.first { $0.contains("整理后") })
        #expect(!texts.contains { $0.contains("不能出去") })
        #expect(clip.contains("第一段有重要的话，`a ==b== c` 不算。") && clip.contains("原网页：http://example.com/a") && clip.contains("## 原文"))
        // The phone draws only pictures that stand alone, also those that were links.
        let lines = clip.components(separatedBy: "\n")
        #expect(["![图](attachments/0123456789abcdef.png)", "![连着](attachments/0123456789abcdef.png)", "![](attachments/none.png)"].allSatisfy(lines.contains))
        #expect(clip.contains("另一篇") && clip.contains("https://example.com/p.png"))
        #expect(!clip.contains("读后感") && !clip.contains("note-1") && !clip.contains("我的备注"))
        #expect(episode.contains("## 小结") && episode.contains("整理后的话。") && episode.contains("## 整理稿") && !episode.contains("原始的话") && !episode.contains("../"))
        let state = try String(contentsOf: #require(FileManager.default.contentsOfDirectory(at: target.appendingPathComponent("Reading"), includingPropertiesForKeys: nil).first), encoding: .utf8)
        #expect(["我的批注", "很好。", "我的备注", "标签一"].allSatisfy(state.contains))
        #expect(FileManager.default.fileExists(atPath: target.appendingPathComponent("Feeds/manual").path))

        let again = try await PhoneExport.copy(library, to: target, log: log, subscriptions: list, load: Self.offline).1
        #expect((again.added, again.known, again.feeds) == (0, 3, 0))
        #expect(try JSONDecoder().decode([PhoneExport.Row].self, from: Data(contentsOf: ledger)) == rows)

        // With the network the picture comes along. An article that lies there already gets it only when that is asked for.
        #expect(try await PhoneExport.copy(library, to: target, load: Self.web).1.repaired == 0)
        let (mended, repaired) = try await PhoneExport.copy(library, to: target, repairs: true, load: Self.web)
        #expect((repaired.repaired, repaired.added, mended.loaded, mended.webPictures) == (1, 0, 1, 0))
        let whole = try folders.map { try String(contentsOf: $0.appendingPathComponent("body-1.md"), encoding: .utf8) }.first { $0.contains("第一段") }
        #expect(whole?.contains("https://example.com/p.png") == false && whole?.contains("](<网页-1-图片-1.png>)") == true)
        let kept = try String(contentsOf: #require(FileManager.default.contentsOfDirectory(at: target.appendingPathComponent("Reading"), includingPropertiesForKeys: nil).first), encoding: .utf8)
        #expect(["我的批注", "很好。", "我的备注", "标签一"].allSatisfy(kept.contains))

        // An iPad or a Duo may have the large file too.
        let wide = root.appendingPathComponent("wide/Local")
        #expect(try await PhoneExport.copy(library, to: wide, limit: PhoneExport.largestThere, load: Self.offline).0.tooLarge == 0)

        // What the web no longer has stays on the phone.
        #expect(try await PhoneExport.copy(library, to: target, repairs: true, load: Self.offline).1.repaired == 0)

        // A drawing on the web comes as a photo.
        let svg = Data(#"<svg xmlns="http://www.w3.org/2000/svg" width="80" height="80"><rect width="80" height="80" fill="red"/></svg>"#.utf8)
        let drawn = root.appendingPathComponent("drawn/Local")
        let (sketched, _) = try await PhoneExport.copy(library, to: drawn, load: { .init(svg, $0.url!) })
        #expect((sketched.loaded, sketched.webPictures) == (1, 0))

        // A small batch has the same ids, so the whole export later adds only the rest.
        let small = root.appendingPathComponent("small/Local")
        let first = try await PhoneExport.copy(library, to: small, some: 0, load: Self.offline).1
        #expect((first.added, first.known) == (1, 0))
        let rest = try await PhoneExport.copy(library, to: small, load: Self.offline).1
        #expect((rest.added, rest.known) == (2, 1))
        await #expect(throws: LibraryIssue.self) { try await PhoneExport.copy(library, to: library.appendingPathComponent("x/y")) }
    }
}
