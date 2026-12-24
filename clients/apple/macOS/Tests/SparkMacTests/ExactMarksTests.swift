import AppKit
import Foundation
import SparkCore
import SparkMobile
import SwiftUI
import Testing
@testable import SparkMac

/// Marks on exact words in the page 「阅读与标记」. The stub answers like a service that the phone uses as well.
@MainActor
struct ExactMarksTests {
    private static let body = #"  第一段，先列出两项**安排**。\n\n- 甲事项\n- 乙事项\n\n最后一段，值得留意。"#
    private static let access = #"{"version":1,"workspace":"w","service":"cloud","member":"m","role":"member","paired":false,"continuity":{"version":1,"personal":true}}"#
    private static let receipt = #"{"version":3,"confirmedAt":1}"#

    private func mark(_ note: String = "手机上写的", state: String = "current", paragraph: Int = 0, _ start: Int = 9, _ end: Int = 17,
                      _ quote: String = "两项**安排**") -> String {
        let place = state == "changed" ? "" : #""paragraph":\#(paragraph),"start":\#(start),"end":\#(end),"#
        return #"{"section":"body","state":"\#(state)",\#(place)"quote":"\#(quote)","note":"\#(note)","updatedAt":1766540000}"#
    }
    private func state(_ version: Int, _ marks: [String: String], rev: Int = 4, fields: String = "") -> String {
        let list = marks.sorted { $0.key < $1.key }.map { #""\#($0.key)":\#($0.value)"# }.joined(separator: ",")
        return #"{"version":\#(version),"sourceRev":4,"rev":\#(rev),"fields":{\#(fields)"marksByID":{\#(list)}}}"#
    }
    private func reply(_ json: String) throws -> PersonalStateReply { try JSONDecoder().decode(PersonalStateReply.self, from: Data(json.utf8)) }
    private var text: String {
        #"{"kind":"doc","id":"d","title":"合成文章","rev":4,"owner":"m","body":"\#(Self.body)","summary":"","version":1,"section":"body","paragraph":0,"marks":[]}"#
    }
    private func link(_ stub: PublicStub) throws -> ServiceLink {
        let api = try ServiceConnection(address: "https://fixture.invalid", token: String(repeating: "x", count: 32)) { try await stub.answer($0) }
        let info = #"{"version":1,"workspace":"w","service":"cloud","member":"m","role":"member","paired":false,"episode":false,"remaining":3,"#
            + #""continuity":{"version":1,"personal":true,"exactMarks":true,"recent":true,"review":true,"handoff":true}}"#
        return ServiceLink(api: api, info: try JSONDecoder().decode(ServiceConnection.Info.self, from: Data(info.utf8)))
    }
    private func door(_ stub: PublicStub) throws -> ExactMarksModel.Door {
        let link = try link(stub)
        return .init(link: link, origin: .init(kind: "doc", id: "d", rev: 4), authorize: {},
                     state: { try await link.api.call("personal_get", ["target": ["kind": "doc", "id": "d"]]) })
    }
    private func model(_ marks: [String: String]) async throws -> ExactMarksModel {
        let model = ExactMarksModel()
        model.open(try JSONDecoder().decode(PersonalReader.self, from: Data(text.utf8)))
        await model.take(try reply(state(2, marks)))
        return model
    }
    private func sent(_ stub: PublicStub) async throws -> [String: Any] {
        try #require(try await stub.bodies("personal_patch").last as? [String: Any])
    }
    private func select(_ model: ExactMarksModel, _ words: String) throws {
        let passages = model.blocks[.body]!.compactMap { block -> ([Int], String)? in
            switch block.kind { case .paragraph(let text), .item(let text, _, _): ([block.id], ArticleText.plain(text)); default: nil }
        }
        let (path, plain) = try #require(passages.first { $0.1.contains(words) }), range = try #require(plain.range(of: words))
        let start = plain.unicodeScalars.distance(from: plain.startIndex, to: range.lowerBound)
        model.selection = .init(section: .body, path: path, range: start..<start + words.unicodeScalars.count)
    }

    @Test func showsThePhoneMarksOnTheWordsOfTheScreen() async throws {
        let model = try await model(["A-1": mark(), "gone": mark("旧笔记", state: "changed"), "odd": #"{"section":"cover"}"#])
        #expect(model.marks.keys.sorted() == ["A-1", "gone"])
        #expect(model.spots["A-1"]?.words == "两项安排")
        #expect(model.shown(.body, [0]).map(\.id) == ["A-1"])
        #expect(model.ordered.map(\.id) == ["A-1", "gone"])
        // Another revision has other places.
        await model.take(try reply(state(3, [:], rev: 5)))
        #expect(model.marks.count == 2)
    }

    @Test func marksSelectedWordsAtTheirPlaceInTheMarkdown() async throws {
        let model = try await model([:])
        for (words, paragraph, start, end, quote) in [("两项安排", 0, 9, 17, "两项**安排**"), ("乙事项", 1, 8, 11, "乙事项"), ("值得", 2, 5, 7, "值得")] {
            try select(model, words)
            let stub = PublicStub(["personal_patch": [.json(#"{"version":9}"#)], "personal_get": [.json(state(2, [:]))]])
            let found = try #require(model.marking()), change = try #require(found.change)
            try await model.perform(change, through: try door(stub))
            let body = try await sent(stub), set = try #require((body["set"] as? [String: Any])?["marksByID"] as? NSDictionary)
            #expect(set == [found.id: ["section": "body", "paragraph": paragraph, "start": start, "end": end, "quote": quote, "note": ""]])
            #expect(body["sourceRev"] as? Int == 4 && body["baseVersion"] as? Int == 2)
        }
    }

    @Test func theSameWordsOpenTheMarkThatIsThere() async throws {
        let model = try await model(["m1": mark()])
        try select(model, "两项安排")
        let found = try #require(model.marking())
        #expect(found.change == nil && found.id == "m1")
    }

    @Test func keepsBothNotesWhenTwoDevicesWrote() async throws {
        let model = try await model(["m1": mark()])
        model.edit("m1")
        model.editing?.text = "电脑改的"
        let stub = PublicStub(["personal_patch": [.status(409, "revision_conflict"), .json(#"{"version":4}"#)],
                               "personal_get": [.json(state(3, ["m1": mark("手机又改")])), .json(state(4, ["m1": mark("手机又改"), "x": mark("电脑改的")]))]])
        try await model.perform(try #require(model.written()), through: try door(stub))
        let set = try #require((try await sent(stub)["set"] as? [String: Any])?["marksByID"] as? [String: [String: Any]])
        #expect(set.count == 1 && set["m1"] == nil && set.values.first?["note"] as? String == "电脑改的")
        #expect(model.notice.contains("两份都留着") && !model.isUnsaved && model.marks.count == 2)
    }

    /// The page reads the marks again in the background, so the version alone does not tell that the note is another one.
    @Test func aNoteReadMeanwhileIsNotOverwritten() async throws {
        let model = try await model(["m1": mark()])
        model.edit("m1")
        model.editing?.text = "电脑改的"
        await model.take(try reply(state(3, ["m1": mark("手机又改")])))
        #expect(model.editing?.text == "电脑改的")
        let stub = PublicStub(["personal_patch": [.json(#"{"version":4}"#)], "personal_get": [.json(state(4, ["m1": mark("手机又改")]))]])
        try await model.perform(try #require(model.written()), through: try door(stub))
        let set = try #require((try await sent(stub)["set"] as? [String: Any])?["marksByID"] as? [String: Any])
        #expect(set["m1"] == nil)
    }

    @Test func doesNotDeleteWhatAnotherDeviceJustWrote() async throws {
        let model = try await model(["m1": mark()])
        let stub = PublicStub(["personal_patch": [.status(409, "revision_conflict")], "personal_get": [.json(state(3, ["m1": mark("手机又改")]))]])
        try await model.perform(try #require(model.removal("m1")), through: try door(stub))
        #expect(try await stub.bodies("personal_patch").count == 1)
        #expect(model.marks["m1"]?.note == "手机又改" && model.pending == nil && model.notice.contains("没有删除"))
    }

    @Test func keepsAChangeThatDidNotArriveAndSendsItOnce() async throws {
        let model = try await model([:])
        try select(model, "值得")
        let found = try #require(model.marking()), change = try #require(found.change)
        let stub = PublicStub(["personal_patch": [.fail(.notConnectedToInternet), .status(409, "revision_conflict")],
                               "personal_get": [.json(state(3, [found.id: mark("", paragraph: 2, 5, 7, "值得")]))]])
        try await model.perform(change, through: try door(stub))
        #expect(model.pending == change && model.isUnsaved && !model.busy)
        // It had arrived although nobody said so.
        try await model.perform(change, through: try door(stub))
        #expect(model.pending == nil && !model.isUnsaved && model.marks.count == 1)
    }

    @Test func refusedNotesStayReadableAndLostAccessIsReported() async throws {
        let model = try await model(["m1": mark()])
        model.edit("m1")
        model.editing?.text = "写了很多"
        try await model.perform(try #require(model.written()), through: try door(PublicStub(["personal_patch": [.status(413, "too_many_marks")]])))
        #expect(model.kept == ["写了很多"] && model.unsavedText == "写了很多" && model.pending == nil)
        model.edit("m1")
        model.editing?.text = "空间满了"
        try await model.perform(try #require(model.written()), through: try door(PublicStub(["personal_patch": [.status(413, "storage_limit")]])))
        #expect(model.kept.last == "空间满了" && model.notice.contains("存储空间已满"))
        model.edit("m1")
        model.editing?.text = "还想写"
        await #expect(throws: ServiceConnection.Failure.self) {
            try await model.perform(try #require(model.written()), through: try door(PublicStub(["personal_patch": [.status(404, "not_found")]])))
        }
        #expect(model.unsavedText.contains("还想写"))
    }

    @Test func aNoteWhoseMarkIsGoneCanStillBeSaved() async throws {
        let model = try await model(["m1": mark("手机上写的\\n")])
        model.edit("m1")
        // The end of the note is no change.
        #expect(!model.isUnsaved && model.written() == nil)
        await model.take(try reply(state(3, [:])))
        #expect(model.editing == nil)
        await model.take(try reply(state(4, ["m1": mark()])))
        model.edit("m1")
        model.editing?.text = "写到一半"
        await model.take(try reply(state(5, [:])))
        #expect(model.orphan?.text == "写到一半")
        let stub = PublicStub(["personal_patch": [.json(#"{"version":6}"#)], "personal_get": [.json(state(6, ["m1": mark("写到一半")]))]])
        try await model.perform(try #require(model.written()), through: try door(stub))
        let set = try #require((try await sent(stub)["set"] as? [String: Any])?["marksByID"] as? [String: [String: Any]])
        #expect(set["m1"]?["note"] as? String == "写到一半" && set["m1"]?["quote"] as? String == "两项**安排**")
        #expect(model.orphan == nil && !model.isUnsaved)
    }

    @Test func olderRepliesAreIgnoredExceptAfterARestore() async throws {
        let model = try await model(["m1": mark()])
        await model.take(try reply(state(1, [:])))
        #expect(model.marks.count == 1)
        await model.take(try reply(state(1, [:]).replacingOccurrences(of: #""rev":4,"#, with: #""rev":4,"restored":"r1","#)))
        #expect(model.marks.isEmpty && model.version == 1)
    }

    @Test func confirmsANewPlace() async throws {
        let model = try await model(["m1": mark(state: "moved")])
        let stub = PublicStub(["personal_patch": [.json(#"{"version":3}"#)], "personal_get": [.json(state(3, ["m1": mark()]))]])
        try await model.perform(.confirm("m1"), through: try door(stub))
        let set = try #require((try await sent(stub)["set"] as? [String: Any])?["marksByID"] as? NSDictionary)
        #expect(set == ["m1": ["section": "body", "paragraph": 0, "start": 9, "end": 17, "quote": "两项**安排**", "note": "手机上写的"]])
        #expect(model.marks["m1"]?.state == .current)
    }

    /// The real page: the phone's mark is drawn, words are selected in the text and marked with the button.
    @Test func thePageShowsAndMakesMarks() async throws {
        let stub = PublicStub(["capabilities": [.json(Self.access)], "reader": [.json(text)], "personal_patch": [.json(Self.receipt)],
                               "personal_get": [.json(state(2, ["m1": mark()])), .json(state(3, ["m1": mark(), "m2": mark("", paragraph: 2, 5, 7, "值得")]))]])
        let scene = PublicSceneWindow(PersonalSheet(link: try link(stub), origin: ReviewOrigin(kind: "doc", id: "d", rev: 4), composer: PublicationComposer()))
        defer { scene.close() }
        func views(_ view: NSView) -> [NSTextView] { (view as? NSTextView).map { [$0] } ?? view.subviews.flatMap(views) }
        func words(_ text: String) -> NSTextView? { views(scene.content).first { $0.string.contains(text) && !$0.isEditable } }
        func marked(_ view: NSTextView?) -> [String] {
            var result = [String]()
            guard let storage = view?.textStorage else { return [] }
            storage.enumerateAttribute(.link, in: NSRange(location: 0, length: storage.length)) { link, range, _ in
                if let id = link.flatMap(MarkedDrawing.mark) { result.append(id + ":" + (storage.string as NSString).substring(with: range)) }
            }
            return result
        }
        try await scene.wait("手机的划线") { !marked(words("两项安排")).isEmpty }
        #expect(marked(words("两项安排")).joined().replacingOccurrences(of: "m1:", with: "") == "两项安排")
        let last = try #require(words("值得留意"))
        #expect(last.frame.height > 10 && last.frame.width > 200)
        last.setSelectedRange((last.string as NSString).range(of: "值得"))
        try await scene.press("exact.mark")
        try await scene.wait("新划线") { marked(words("值得留意")) == ["m2:值得"] }
        let set = try #require((try await sent(stub)["set"] as? [String: Any])?["marksByID"] as? [String: [String: Any]])
        #expect(set.values.first?["quote"] as? String == "值得")
        if let folder = ProcessInfo.processInfo.environment["SPARK_SNAPSHOT_DIR"] {
            let view = scene.content, image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: image)
            try #require(image.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: folder).appendingPathComponent("精确划线.png"))
        }
    }

    /// A long text opens at the saved paragraph, and the marks of the phone further down are drawn there.
    @Test func aLongTextOpensAtTheSavedParagraph() async throws {
        let body = (0..<60).map { "第 \($0) 段，这里有一些可以换行的文字，用来把这一段撑得长一些，看看滚动以后位置对不对。" }.joined(separator: #"\n\n"#)
        let long = #"{"kind":"doc","id":"d","title":"长文","rev":4,"owner":"m","body":"\#(body)","summary":"","version":1,"section":"body","paragraph":30,"marks":[]}"#
        let stub = PublicStub(["capabilities": [.json(Self.access)], "reader": [.json(long)],
                               "personal_get": [.json(state(2, ["m1": mark("", paragraph: 31, 0, 6, "第 31 段")]))]])
        let scene = PublicSceneWindow(PersonalSheet(link: try link(stub), origin: ReviewOrigin(kind: "doc", id: "d", rev: 4), composer: PublicationComposer()))
        defer { scene.close() }
        func views(_ view: NSView) -> [NSTextView] { (view as? NSTextView).map { [$0] } ?? view.subviews.flatMap(views) }
        func visible() -> [String] { views(scene.content).filter { !$0.isEditable && !$0.visibleRect.isEmpty }.map(\.string) }
        try await scene.wait("第 30 段") { visible().contains { $0.hasPrefix("第 30 段") } }
        #expect(!visible().contains { $0.hasPrefix("第 0 段") })
        if let folder = ProcessInfo.processInfo.environment["SPARK_SNAPSHOT_DIR"] {
            let view = scene.content, image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: image)
            try #require(image.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: folder).appendingPathComponent("精确划线-长文.png"))
        }
    }
}
