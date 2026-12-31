import Foundation
import SparkCore
import Testing
@testable import SparkMobile

@MainActor @Suite final class ReadingTests {
    /// Lists and pages do not keep their connection alive. The app's session does.
    private var held = [MobileSession]()

    @Test func shelfMarginsAndExplicitPhoneWidthSurviveRestoringSettings() throws {
        let decoder = JSONDecoder()
        var style = try decoder.decode(ReadingStyle.self, from: Data(#"{"margin":21}"#.utf8))
        #expect([19.0, 21, 24, 44].map(style.resolvedMargin) == [19, 21, 24, 44])
        style.margin = 21
        let saved = try decoder.decode(ReadingStyle.self, from: JSONEncoder().encode(style))
        #expect(saved.resolvedMargin(44) == 21)
        style.resetMargin()
        #expect(style.resolvedMargin(44) == 44)
        let legacy = try decoder.decode(ReadingStyle.self, from: Data(#"{"margin":28}"#.utf8))
        #expect(legacy.resolvedMargin(24) == 28)
    }

    func connection(_ service: FakeService) async throws -> Connection {
        let session = await connect(service)
        held.append(session)
        return try #require(session.connection)
    }

    nonisolated static func row(_ id: String, kind: String = "doc", updated: Int = 9) -> [String: Any] {
        ["kind": kind, "id": id, "title": id, "rev": 1, "updated": updated]
    }

    nonisolated static func document(_ id: String, kind: String = "doc", rev: Int = 1, body: String, summary: String = "",
                                             section: String = "body", paragraph: Int = 0) -> [String: Any] {
        ["kind": kind, "id": id, "title": id, "rev": rev, "updated": 9, "body": body, "summary": summary, "section": section,
         "paragraph": paragraph, "marks": [], "version": 0]
    }

    @Test func pagesJoinWithoutRepeatsAndStop() async throws {
        let service = FakeService()
        await service.set {
            $0.shelfPages["|"] = ["items": [Self.row("a"), Self.row("a", kind: "job")], "next": "1"]
            $0.shelfPages["|1"] = ["items": [Self.row("a"), Self.row("b")], "next": "1"]
        }
        let list = try await connection(service).shelf
        await list.reload()
        #expect(list.items.map(\.id) == ["a", "a"] && list.hasMore)
        await list.loadMore()
        #expect(list.items.map(\.id) == ["a", "a", "b"] && !list.hasMore)
        await list.loadMore()
        #expect(await service.operations.filter { $0 == "shelf" }.count == 2)
    }

    @Test func searchReplacesTheListAndFailureKeepsIt() async throws {
        let service = FakeService()
        await service.set {
            $0.shelfPages["|"] = ["items": [Self.row("a")], "next": NSNull()]
            $0.shelfPages["能源|"] = ["items": [], "next": NSNull()]
        }
        let session = await connect(service)
        let list = try #require(session.connection).shelf
        await list.reload()
        await list.reload(query: "坏")
        #expect(list.items.map(\.id) == ["a"] && list.query.isEmpty && list.problem != nil)
        await list.reload(query: "能源")
        #expect(list.items.isEmpty && list.loaded && list.query == "能源" && list.problem == nil)
        #expect(session.connection != nil)
    }

    @Test func todayHasNoEndAndMovesOnAfterMidnight() async throws {
        let service = FakeService()
        await service.set { $0.shelfPages["|"] = ["items": [], "next": NSNull()] }
        let list = try await connection(service).today
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        await list.reload(now: now)
        await list.refreshAfterMidnight(now: now)
        await list.refreshAfterMidnight(now: now.addingTimeInterval(86_400))
        let starts = await service.calls.filter { $0.operation == "shelf" }.map {
            ((try! JSONSerialization.jsonObject(with: $0.body)) as! [String: Any])["today"] as! Int
        }
        #expect(starts == [0, 0] && !list.isYesterday(now.addingTimeInterval(86_400)) && list.isYesterday(now))
    }

    @Test(arguments: [false, true], [403, 404]) func withdrawnArticleDisappears(whilePicturesLoad: Bool, status: Int) async throws {
        let service = FakeService()
        await service.set {
            $0.shelfPages["|"] = ["items": [Self.row("a"), Self.row("b")], "next": NSNull()]
            $0.documents["a"] = Self.document("a", body: "只给你看的正文\n\n![图](a.png)")
        }
        let connection = try await self.connection(service)
        await connection.shelf.reload()
        let page = connection.page(connection.shelf.items[0])
        await page.open()
        #expect(page.document != nil)
        await service.set { if status == 403 { $0.refused = ["a"] } else { $0.documents = [:] } }
        if whilePicturesLoad { await page.loadPictures() } else { await page.open() }
        #expect(page.document == nil && page.blocks.isEmpty && page.problem?.contains(status == 403 ? "没有权限" : "找不到") == true)
        #expect(connection.shelf.items.map(\.id) == ["b"] && !connection.ended)
    }

    @Test func endlessQuotesDoNotCrash() {
        #expect(ArticleBlock.parse(String(repeating: ">", count: 100_000) + " 字").count == 1)
    }

    @Test func anEditedArticleIsReadAgain() async throws {
        let service = FakeService()
        await service.set { $0.documents["a"] = Self.document("a", body: "旧") }
        let page = try await connection(service).page(ShelfItem.sample("a"))
        await page.open()
        await service.set { $0.documents["a"] = Self.document("a", rev: 2, body: "新") }
        await page.open()
        #expect(page.document?.body == "新" && page.current.count == 1)
    }

    @Test func eachDraftKeepsItsOwnPlace() async throws {
        let service = FakeService()
        await service.set {
            $0.documents["e"] = Self.document("e", kind: "job", body: "一\n\n二\n\n三", summary: "甲\n\n乙", section: "body", paragraph: 2)
        }
        let connection = try await self.connection(service)
        let item = ShelfItem.sample("e", kind: "job")
        let page = connection.page(item)
        await page.open()
        #expect(page.sections == [.summary, .body] && page.section == .body && page.place == 2)
        page.show(.summary)
        #expect(page.place == nil)
        page.place = 1
        page.show(.body)
        #expect(page.place == 2)
        // Coming back finds the same page.
        #expect(connection.page(item) === page && connection.page(item).document != nil)
        #expect(!page.showsPictures)
    }

    @Test func picturesAreCheckedAndFetchedOnlyWhenShown() async throws {
        let data = Data("picture".utf8)
        let service = FakeService()
        await service.set {
            $0.documents["p"] = Self.document("p", body: "![[图.png]]")
            $0.documents["q"] = Self.document("q", body: "![外部](https://example.com/a.png)")
            $0.contents["p"] = ["id": "p", "title": "p", "rev": 1, "body": "", "archived": false, "owner": "owner", "attachments": [
                ["name": "图.png", "data": data.base64EncodedString(), "sha256": SparkTransport.fingerprint(data)],
                ["name": "坏.png", "data": data.base64EncodedString(), "sha256": String(repeating: "0", count: 64)]
            ]]
        }
        let connection = try await self.connection(service)
        let plain = connection.page(.sample("q"))
        await plain.open()
        await plain.loadPictures()
        #expect(plain.pictures == .none)
        let page = connection.page(.sample("p"))
        await page.open()
        await page.loadPictures()
        #expect(page.pictures == .ready && page.files == ["图.png": data])
        #expect(await service.operations.filter { $0 == "read" }.count == 1)
    }

    @Test func aNewerRevisionIsReadAgain() async throws {
        let service = FakeService()
        await service.set {
            $0.documents["p"] = Self.document("p", body: "旧 \n\n![[图.png]]")
            $0.contents["p"] = ["id": "p", "title": "p", "rev": 2, "body": "", "archived": false, "owner": "owner", "attachments": []]
        }
        let page = try await connection(service).page(.sample("p"))
        await page.open()
        await service.set { $0.documents["p"] = Self.document("p", rev: 2, body: "新 \n\n![[图.png]]") }
        await page.loadPictures()
        #expect(page.document?.rev == 2 && page.pictures == .none)
        await page.loadPictures()
        #expect(page.pictures == .ready)
    }

    @Test func readingNeverWrites() async throws {
        let service = FakeService()
        await service.set {
            $0.shelfPages["|"] = ["items": [Self.row("p")], "next": NSNull()]
            $0.documents["p"] = Self.document("p", body: "一")
        }
        let session = await connect(service)
        let connection = try #require(session.connection)
        await connection.today.reload()
        await connection.page(.sample("p")).open()
        await session.disconnect()
        #expect(Set(await service.operations) == ["redeem", "pair_status", "capabilities", "shelf", "reader", "pair_leave"])
    }
}

@Suite struct ArticleTests {
    private func kinds(_ text: String) -> [ArticleBlock.Kind] { ArticleBlock.parse(text).map(\.kind) }

    @Test func paragraphNumbersMatchTheService() {
        let texts = [
            "一\n\n二\n三\n\n\n四", "\n\n  \n一\n \t\n二", "一\r\n\r\n二", "```\na\n\nb\n```\n\n后", "<!-- a\n\nb -->\n\n正文",
            "---\ntitle: x\n---\n\n一\n\n二", "\u{3000}\n\n一", "| a |\n|---|\n| b |\n\n后", "> 引\n\n- 一\n- 二\n\n尾"
        ]
        for text in texts {
            let paragraphs = SparkText.paragraphs(text)
            for block in ArticleBlock.parse(text) {
                #expect(paragraphs.indices.contains(block.paragraph), "\(text)")
                guard paragraphs.indices.contains(block.paragraph) else { continue }
                let words: String? = switch block.kind {
                case .paragraph(let text), .heading(_, let text), .item(let text, _, _): text
                default: nil
                }
                if let words { #expect(paragraphs[block.paragraph].contains(words), "\(text)") }
            }
        }
    }

    @Test func blocks() {
        #expect(kinds("# 甲\n\n正文\n第二行") == [.heading(level: 1, "甲"), .paragraph("正文\n第二行")])
        #expect(kinds("- 一\n  续\n  - 二\n3. 三\n- [x] 四") == [
            .item("一\n续", marker: "•", depth: 0), .item("二", marker: "•", depth: 1),
            .item("三", marker: "3.", depth: 0), .item("四", marker: "☑", depth: 0)
        ])
        #expect(kinds("| 甲 | 乙 |\n|---|:-:|\n| [[a|b]] | c \\| d |") == [.table(header: ["甲", "乙"], rows: [["[[a|b]]", "c | d"]])])
        #expect(kinds("a | b\n\n---") == [.paragraph("a | b"), .rule])
        #expect(kinds("```swift\nlet a = 1\n\n# b\n```") == [.code("let a = 1\n\n# b")])
        #expect(kinds("![[图.png|300]]\n![说明](attachments/a%20b.png)") == [
            .image(alt: "", source: "图.png"), .image(alt: "说明", source: "attachments/a%20b.png")
        ])
        #expect(kinds("前<!-- 藏 -->后") == [.paragraph("前后")])
        guard case .quote(let inner) = kinds("> [!note] 提示\n> 内容").first else { Issue.record("no quote"); return }
        #expect(inner.map(\.kind) == [.paragraph("**提示**"), .paragraph("内容")])
        #expect(ArticleBlock.parse("# 甲\n\n乙", title: "甲").map(\.kind) == [.paragraph("乙")])
        #expect(ArticleBlock.parse("---\na\n---\nx").count == 1 && ArticleBlock.parse("").isEmpty)
    }

    @Test func attachmentsStayInsideTheDocument() {
        #expect(ArticleBlock.attachment("attachments/a%20b.png") == "a b.png")
        for outside in ["https://example.com/a.png", "//example.com/a.png", "/etc/a.png", "data:image/png;base64,AA", "file:///a.png"] {
            #expect(ArticleBlock.attachment(outside) == nil)
        }
    }

    @Test func inlineStyles() {
        let text = ArticleText.inline("他说**“好”**字，==划线==，[网](https://example.com) [坏](javascript:alert) [[库/篇|名]] `**a**`")
        #expect(String(text.characters) == "他说“好”字，划线，网 坏 名 **a**")
        #expect(text.runs.contains { $0.inlinePresentationIntent == .stronglyEmphasized && String(text[$0.range].characters) == "“好”" })
        #expect(text.runs.contains { $0[HighlightAttribute.self] == true && String(text[$0.range].characters) == "划线" })
        #expect(text.runs.compactMap(\.link) == [URL(string: "https://example.com")!])
        #expect(String(ArticleText.inline("a\u{E000}b **c").characters) == "ab **c")
    }

    @Test func longTextIsFast() {
        let text = (0..<4000).map { "**说话人**：第 \($0) 段，一些 `代码` 和 [链接](https://example.com)。" }.joined(separator: "\n\n")
        let start = Date()
        #expect(ArticleBlock.parse(text).count == 4000)
        #expect(Date().timeIntervalSince(start) < 2)
    }
}
