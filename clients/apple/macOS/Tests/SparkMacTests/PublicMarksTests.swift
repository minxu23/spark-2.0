import AppKit
import Foundation
import SparkCore
import SwiftUI
import Testing
@testable import SparkMac

/// Pictures, public marks and counting. Replies follow the stage 18 Cloud service. All content is synthetic.
@MainActor
struct PublicMarksTests {
    private static let extra = #","publicSources":true,"publicationPictures":true,"publicMarks":true"#
    private static let pixel = #"{"type":"image/png","data":"iVBORw0KGgoAAAANSUhEUgAAADwAAAAoCAIAAAAt2Q6oAAAAQklEQVR4nO3OAQkAIBAAMaMZxUhGNob3MFiArX3POOv7QDpMWlo6QFpaOkBaWjpAWlo6QFpaOkBaWjpAWlo6YGT6AfIUIqaa/UCfAAAAAElFTkSuQmCC"}"#
    private static let receipt = #"{"id":"p","kind":"clip","title":"t","text":"x","nickname":"n","created":1767600000,"withdrawn":0,"seq":1}"#

    private func link(_ stub: PublicStub, member: String = "m", extra: String = PublicMarksTests.extra) throws -> ServiceLink {
        let api = try ServiceConnection(address: "https://fixture.invalid", token: String(repeating: "x", count: 32)) {
            try await stub.answer($0)
        }
        let info = #"{"version":1,"workspace":"w","service":"cloud","member":"\#(member)","role":"member","paired":false,"#
            + #""episode":false,"publicationHistory":true,"deletionState":"active","continuity":{"version":1,"personal":true},"remaining":3\#(extra)}"#
        return ServiceLink(api: api, info: try JSONDecoder().decode(ServiceConnection.Info.self, from: Data(info.utf8)))
    }

    private func text(rev: Int = 4, body: String = #"第一段\n\n第二段\n\n第三段"#, owner: String = "m") -> String {
        #"{"kind":"doc","id":"d","title":"合成文章","rev":\#(rev),"owner":"\#(owner)","body":"\#(body)","summary":"","#
            + #""version":1,"section":"body","paragraph":1,"marks":[{"section":"body","paragraph":1,"note":"我的看法"},{"section":"body","paragraph":2,"note":""}]}"#
    }
    private func reader(_ json: String) throws -> PersonalReader {
        try JSONDecoder().decode(PersonalReader.self, from: Data(json.utf8))
    }
    private func marks(counting: Bool = false, counts: String = #"{"paragraph":1,"count":2}"#, place: String = "1") -> String {
        #"{"listed":true,"counting":\#(counting),"counts":[\#(counts)],"notes":[{"id":"n","kind":"annotation","title":"t","#
            + #""text":"> 第二段\n\n公开的看法","nickname":"读者","created":1767600000,"withdrawn":0,"seq":2,"paragraph":\#(place),"mine":false}]}"#
    }
    private func copy(_ names: [String]) -> String {
        let list = names.map { #"{"name":"\#($0)","type":"image/png","bytes":9}"# }.joined(separator: ",")
        return #"{"title":"合成剪藏","text":"正文","url":"","notes":0,"images":2,"localPaths":false,"rev":4,"pictures":[\#(list)]}"#
    }
    private func settle(_ model: PublicMarksModel) async { while model.busy { await Task.yield() } }
    private func settle(_ composer: PublicationComposer) async { while composer.isLoadingPictures { await Task.yield() } }

    /// A composer that holds one own document with its pictures already loaded.
    private func prepared(_ names: [String], _ stub: PublicStub, _ link: ServiceLink) async throws -> PublicationComposer {
        await stub.set("publication_prepare", [.json(copy(names))])
        let composer = PublicationComposer()
        composer.choose()
        try await composer.prepare("d", on: link)
        await settle(composer)
        composer.draft.nickname = "读者"
        composer.draft.confirmsRights = true
        return composer
    }

    // Paragraph numbers

    /// Expected values come from `public_marks.paragraphs` in the service, run on the same text.
    @Test func paragraphsMatchTheService() {
        let cases: [(String, [String])] = [
            ("\u{7532}\u{A}\u{A}\u{4E59}\u{A} \u{9}\u{A}\u{A}\u{4E19}",
             ["\u{7532}", "\u{4E59}", "\u{4E19}"]),
            ("\u{7532}\u{D}\u{A}\u{D}\u{A}\u{4E59}\u{D}\u{D}\u{4E19}",
             ["\u{7532}", "\u{4E59}", "\u{4E19}"]),
            ("\u{7532}\u{A}\u{A}\u{3000}\u{A}\u{A}\u{FEFF}\u{A}\u{A}\u{4E59}",
             ["\u{7532}", "\u{4E59}"]),
            ("\u{7532}\u{A}\u{A}\u{200B}\u{A}\u{A}\u{4E59}",
             ["\u{7532}", "\u{200B}", "\u{4E59}"]),
            ("\u{A}\u{A}\u{7532}\u{A}\u{3000}\u{A}\u{4E59}\u{A}\u{A}\u{A}",
             ["\u{7532}\u{A}\u{3000}\u{A}\u{4E59}"]),
            ("# \u{9898}\u{A}\u{A}- \u{4E00}\u{A}- \u{4E8C}\u{A}\u{A}```\u{A}x\u{A}\u{A}y\u{A}```\u{A}\u{A}![\u{56FE}](a.png)",
             ["# \u{9898}", "- \u{4E00}\u{A}- \u{4E8C}", "```\u{A}x", "y\u{A}```", "![\u{56FE}](a.png)"]),
            ("e\u{301}\u{A}\u{A}\u{301}\u{5C3E}\u{A}\u{A}\u{1F469}\u{200D}\u{1F469}\u{200D}\u{1F467}\u{A}\u{A}\u{2028}\u{A}\u{A}\u{672B}",
             ["e\u{301}", "\u{301}\u{5C3E}", "\u{1F469}\u{200D}\u{1F469}\u{200D}\u{1F467}", "\u{672B}"]),
            ("\u{7532}\u{A}\u{B}\u{A}\u{4E59}\u{A}\u{A}\u{C}\u{A}\u{A}\u{4E19}\u{0}",
             ["\u{7532}\u{A}\u{B}\u{A}\u{4E59}", "\u{4E19}\u{0}"])
        ]
        for (text, expected) in cases {
            #expect(SparkText.paragraphs(text).map { Array(SparkText.trimECMAScriptWhitespace($0).unicodeScalars) }
                    == expected.map { Array($0.unicodeScalars) })
        }
    }

    // Older services

    @Test func missingFieldsKeepPicturesAndMarksOff() async throws {
        let stub = PublicStub(["reader": [.json(text())], "publication_publish": [.json(Self.receipt)]])
        let old = try link(stub, extra: #","publicSources":true"#)
        #expect(!old.info.canPublishPictures && !old.info.canUsePublicMarks)
        let model = PublicMarksModel(), item = try reader(text())
        model.load(item, on: old)
        model.count(true, item, on: old)
        #expect(await model.draft(item.marks[0], item, on: old) == nil)
        let composer = try await prepared(["a.png"], stub, old)
        #expect(composer.offered.isEmpty)
        composer.showPreview()
        #expect(await composer.publish(on: old) == .published)
        #expect(await stub.names() == ["publication_prepare", "publication_publish"])
        let body = try #require(try await stub.bodies("publication_publish").first)
        #expect(body["pictures"] == nil && body["anchor"] == nil)
        let plain = try JSONDecoder().decode(PublicationCopy.self, from: Data(
            #"{"title":"t","text":"x","url":"","notes":0,"images":0,"localPaths":false,"rev":1}"#.utf8))
        #expect(plain.pictures == nil)
        #expect(try JSONDecoder().decode(PublicationRecord.self, from: Data(Self.receipt.utf8)).pictures == 0)
        #expect(try !link(stub, extra: Self.extra.replacingOccurrences(of: "true", with: "false")).info.canUsePublicMarks)
    }

    // Pictures

    @Test func picturesStartUnselectedAndRetryIsIdentical() async throws {
        let stub = PublicStub(["publication_picture": [.json(Self.pixel), .status(415, "unsupported_picture"), .json(Self.pixel)],
                               "publication_publish": [.fail(.networkConnectionLost), .json(Self.receipt)]])
        let link = try link(stub)
        let composer = try await prepared(["b.png", "bad.png", "a.png"], stub, link)
        #expect(composer.picked.isEmpty)
        #expect(try await stub.bodies("publication_picture").first == ["document": "d", "rev": 4, "name": "b.png"])
        composer.pick(2, true)
        composer.pick(1, true)
        composer.pick(0, true)
        #expect(composer.chosen == [0, 2])
        composer.showPreview()
        composer.pick(0, false)
        #expect(composer.chosen == [0, 2], "预览后不能再改选")
        #expect(await composer.publish(on: link) == .unknown)
        #expect(await composer.publish(on: link) == .published)
        let sent = try await stub.bodies("publication_publish")
        #expect(sent.count == 2 && sent[0] == sent[1])
        #expect(sent[0]["pictures"] as? [String] == ["b.png", "a.png"])
        #expect(sent[0]["source"] as? NSDictionary == ["id": "d", "rev": 4])
    }

    @Test func atMostNinePictures() async throws {
        let stub = PublicStub(["publication_picture": [.json(Self.pixel)]])
        let composer = try await prepared((0..<11).map { "\($0).png" }, stub, try link(stub))
        for index in 0..<11 { composer.pick(index, true) }
        #expect(composer.chosen == Array(0..<9) && !composer.canPick(9))
        composer.pick(0, false)
        #expect(composer.canPick(9))
    }

    @Test func lostPreviewCanBeLoadedAgain() async throws {
        let stub = PublicStub(["publication_picture": [.fail(.timedOut), .json(#"{"type":"image/svg+xml","data":"PHN2Zy8+"}"#), .json(Self.pixel)]])
        let link = try link(stub)
        let composer = try await prepared(["a.png", "b.png"], stub, link)
        #expect(!composer.canPick(0) && !composer.canPick(1))
        composer.loadPictures(on: link)
        await settle(composer)
        #expect(composer.canPick(0) && !composer.canPick(1))
    }

    @Test func refusedPicturesReturnToEditing() async throws {
        for (reply, keepsSource) in [(PublicStub.Reply.status(409, "revision_conflict"), false),
                                     (.status(415, "unsupported_picture"), true), (.status(404, "picture_not_found"), true)] {
            let stub = PublicStub(["publication_picture": [.json(Self.pixel)], "publication_publish": [reply, .json(Self.receipt)]])
            let link = try link(stub)
            let composer = try await prepared(["a.png"], stub, link)
            composer.pick(0, true)
            composer.showPreview()
            guard case .refused = await composer.publish(on: link) else { Issue.record("应明确没有发布"); continue }
            #expect(composer.step == .editing && !composer.attempted && composer.chosen.isEmpty)
            #expect(!composer.draft.confirmsRights && (composer.draft.source != nil) == keepsSource)
            composer.draft.confirmsRights = true
            composer.showPreview()
            #expect(await composer.publish(on: link) == .published)
            #expect(try await stub.bodies("publication_publish")[1]["pictures"] == nil)
        }
    }

    @Test func latePicturesAreDiscarded() async throws {
        let stub = PublicStub(["publication_picture": [.held(Self.pixel)], "publication_prepare": [.json(copy(["a.png"]))]])
        let link = try link(stub), composer = PublicationComposer(), shelf = PublicPictureShelf()
        composer.choose()
        try await composer.prepare("d", on: link)
        let record = PublicationRecord(id: "p", kind: "clip", title: "t", text: "x", nickname: "n", created: 1,
                                       withdrawn: 0, seq: 1, pictures: 1)
        shelf.load(record, on: link)
        while await stub.waiting < 2 { await Task.yield() }
        composer.close()
        shelf.reset()
        await stub.release()
        try await Task.sleep(for: .milliseconds(50))
        #expect(composer.pictureStates.isEmpty && composer.offered.isEmpty && shelf.states.isEmpty)
    }

    @Test func squareLoadsPicturesOnlyWhenAsked() async throws {
        let stub = PublicStub(["publication_picture": [.json(Self.pixel)]])
        let record = try JSONDecoder().decode(PublicationRecord.self, from: Data((Self.receipt.dropLast() + #","pictures":2}"#).utf8))
        let shelf = PublicPictureShelf()
        #expect(await stub.names().isEmpty)
        shelf.load(record, on: try link(stub))
        while true {
            if case .loading = shelf.states["p"] { await Task.yield() } else { break }
        }
        guard case .ready(let pictures) = shelf.states["p"] else { Issue.record("没有读到图片"); return }
        #expect(pictures.count == 2 && pictures[0].image.width == 60)
        #expect(try await stub.bodies("publication_picture") == [["id": "p", "position": 0], ["id": "p", "position": 1]])
    }

    // Public marks

    @Test func marksAppearOnlyForTheTextOnScreen() async throws {
        let stub = PublicStub(["public_marks": [.json(marks())], "reader": [.json(text())]])
        let link = try link(stub), item = try reader(text()), model = PublicMarksModel()
        model.load(item, on: link)
        await settle(model)
        #expect(model.marks?.count(at: 1) == 2 && model.marks?.count(at: 0) == 0)
        #expect(model.marks?.notes(at: 1).map(\.remark) == ["公开的看法"] && model.marks?.places == [1])

        // A newer version, other text, or a position outside the text on screen gives no numbers at all.
        for (reply, current) in [(marks(), text(rev: 5)), (marks(), text(body: #"新增\n\n第一段\n\n第二段\n\n第三段"#)),
                                 (marks(counts: #"{"paragraph":3,"count":1}"#), text()), (marks(place: "9"), text()),
                                 (marks(counts: #"{"paragraph":1,"count":1},{"paragraph":1,"count":2}"#), text())] {
            await stub.set("public_marks", [.json(reply)])
            await stub.set("reader", [.json(current)])
            model.load(item, on: link)
            await settle(model)
            #expect(model.marks == nil && model.problem == .moved)
            #expect(await model.draft(item.marks[0], item, on: link) == nil)
        }
        #expect(await !stub.names().contains("publication_prepare"))
    }

    @Test func unplacedNotesKeepTheirQuote() throws {
        let value = try JSONDecoder().decode(PublicMarks.self, from: Data(marks(place: "null").utf8))
        #expect(value.loose.map(\.remark) == ["> 第二段\n\n公开的看法"] && value.places == [1])
        let bare = PublicMarks.Note(id: "n", text: "> 第二段", nickname: "读者", created: 1, paragraph: 1, mine: true)
        #expect(bare.remark == "划线")
    }

    @Test func materialOfOthersIsNeverAskedFor() async throws {
        let stub = PublicStub([:]), model = PublicMarksModel()
        model.load(try reader(text(owner: "other")), on: try link(stub))
        #expect(!model.busy)
        #expect(await stub.names().isEmpty)
    }

    @Test func noteIsPreviewedThenPublishedBesideTheParagraph() async throws {
        let stub = PublicStub(["public_marks": [.json(marks())], "reader": [.json(text())],
                               "publication_prepare": [.json(#"{"title":"合成文章","quote":"第二段\n续行","url":"https://example.com/0","listed":true}"#)],
                               "publication_publish": [.fail(.timedOut), .json(Self.receipt)]])
        // Marks alone are enough: the reasons must be understood without the public directory.
        let link = try link(stub, extra: #","publicMarks":true"#), item = try reader(text()), model = PublicMarksModel()
        model.load(item, on: link)
        await settle(model)
        let draft = try #require(await model.draft(item.marks[0], item, on: link))
        #expect(draft.text == "> 第二段\n> 续行\n\n我的看法")
        let anchor: NSDictionary = ["kind": "doc", "id": "d", "rev": 4, "paragraph": 1]
        #expect(try await stub.bodies("publication_prepare").first == ["anchor": anchor])
        let composer = PublicationComposer()
        composer.annotate(draft)
        #expect(composer.isMark && composer.preview == nil)
        composer.draft.nickname = "读者"
        composer.draft.confirmsRights = true
        composer.showPreview()
        #expect(await composer.publish(on: link) == .unknown)
        #expect(await composer.publish(on: link) == .published)
        let sent = try await stub.bodies("publication_publish")
        #expect(sent[0] == sent[1] && sent[0]["anchor"] as? NSDictionary == anchor && sent[0]["kind"] as? String == "annotation")
    }

    @Test func unlistedOrChangedTextGoesToTheSquareOnly() async throws {
        let stub = PublicStub(["public_marks": [.json(marks())], "reader": [.json(text())],
                               "publication_prepare": [.json(#"{"title":"合成文章","quote":"第三段","url":"","listed":false}"#),
                                                       .json(#"{"title":"合成文章","quote":"第三段","url":"","listed":true}"#),
                                                       .status(409, "revision_conflict")],
                               "publication_publish": [.status(409, "revision_conflict")]])
        let link = try link(stub), item = try reader(text()), model = PublicMarksModel()
        model.load(item, on: link)
        await settle(model)
        let plain = try #require(await model.draft(item.marks[1], item, on: link))
        #expect(plain.anchor == nil && plain.text == "> 第三段")
        let composer = PublicationComposer()
        composer.annotate(try #require(await model.draft(item.marks[1], item, on: link)))
        composer.draft.nickname = "读者"
        composer.draft.confirmsRights = true
        composer.showPreview()
        guard case .refused(let message) = await composer.publish(on: link) else { Issue.record("应明确没有发布"); return }
        #expect(message.contains("只会显示在广场") && composer.draft.anchor == nil && !composer.draft.confirmsRights)
        #expect(await model.draft(item.marks[1], item, on: link) == nil)
        #expect(model.problem == .moved)
    }

    // Counting

    @Test func countingIsOffUntilChosenAndFollowsTheService() async throws {
        let stub = PublicStub(["public_marks": [.json(marks())], "reader": [.json(text())],
                               "public_count": [.json(marks(counting: true)), .fail(.timedOut), .status(409, "not_public")]])
        let link = try link(stub), item = try reader(text()), model = PublicMarksModel()
        model.load(item, on: link)
        await settle(model)
        #expect(model.marks?.counting == false)
        #expect(await !stub.names().contains("public_count"))
        model.count(true, item, on: link)
        await settle(model)
        #expect(model.marks?.counting == true)
        #expect(try await stub.bodies("public_count").first == ["kind": "doc", "id": "d", "count": true])
        // An unclear result is read again, never assumed.
        model.count(false, item, on: link)
        await settle(model)
        #expect(model.marks?.counting == false && model.notice.contains("没有确认"))
        #expect(await stub.names().suffix(3) == ["public_count", "public_marks", "reader"])
        model.count(true, item, on: link)
        await settle(model)
        #expect(model.notice.contains("公共目录"))
    }

    @Test func leavingWorksAfterTheArticleIsUnlisted() async throws {
        let gone = #"{"listed":false,"counting":false,"counts":[],"notes":[]}"#
        let stub = PublicStub(["public_marks": [.json(gone)], "public_count": [.json(gone)], "reader": [.json(text())]])
        let link = try link(stub), item = try reader(text()), model = PublicMarksModel()
        model.load(item, on: link)
        await settle(model)
        model.count(false, item, on: link)
        await settle(model)
        #expect(try await stub.bodies("public_count") == [["kind": "doc", "id": "d", "count": false]])
        #expect(model.notice.contains("已退出") && model.marks?.listed == false)
    }

    @Test func lateMarksAndCountsAreDiscardedAfterASwitch() async throws {
        let stub = PublicStub(["public_marks": [.held(marks())], "reader": [.json(text())]])
        let first = try link(stub), item = try reader(text()), model = PublicMarksModel()
        model.load(item, on: first)
        while await stub.waiting < 1 { await Task.yield() }
        model.reset()
        await stub.release()
        try await Task.sleep(for: .milliseconds(50))
        #expect(model.marks == nil && !model.busy)
        #expect(await stub.names() == ["public_marks"])

        await stub.set("public_marks", [.json(marks())])
        await stub.set("public_count", [.held(marks(counting: true))])
        model.load(item, on: first)
        await settle(model)
        model.count(true, item, on: first)
        while await stub.waiting < 1 { await Task.yield() }
        model.reset()
        await stub.release()
        try await Task.sleep(for: .milliseconds(50))
        #expect(model.marks == nil && model.notice.isEmpty)
        // The former material does not belong to the new member.
        model.load(item, on: try link(stub, member: "other"))
        #expect(!model.busy && model.marks == nil)
    }

    // Pages

    /// Counts, then opens a note from the reader and publishes it, all through the visible controls.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_SNAPSHOT_DIR"] != nil))
    func publishesFromTheReaderThroughTheVisibleControls() async throws {
        let access = #"{"version":1,"workspace":"w","service":"cloud","member":"m","role":"member","paired":false,"continuity":{"version":1,"personal":true}}"#
        let stub = PublicStub(["capabilities": [.json(access)], "personal_get": [.json(#"{"version":0,"fields":{}}"#)],
                               "reader": [.json(text())], "public_marks": [.json(marks())], "public_count": [.json(marks(counting: true))],
                               "publication_prepare": [.json(#"{"title":"合成文章","quote":"第二段","url":"","listed":true}"#)],
                               "publication_publish": [.json(Self.receipt)]])
        _ = NSApplication.shared
        let host = NSHostingView(rootView: PersonalSheet(link: try link(stub), origin: ReviewOrigin(kind: "doc", id: "d", rev: 4))
            .environment(ReaderPreferences(defaults: nil)).environment(\.publicSnapshotIdentifiers, true))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: host.fittingSize), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }

        func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
        func content() -> NSView { (window.attachedSheet ?? window).contentView! }
        func wait(_ what: String, _ ready: () async -> Bool) async throws {
            for _ in 0..<200 {
                if await ready() { return }
                try await Task.sleep(for: .milliseconds(50))
            }
            Issue.record("等不到 \(what)")
            throw CancellationError()
        }
        func press(_ marker: String) async throws {
            func anchor() -> PublicSceneAnchorView? {
                content().layoutSubtreeIfNeeded()
                return views(content()).compactMap { $0 as? PublicSceneAnchorView }.first { $0.identifier?.rawValue == marker && $0.isEnabled }
            }
            try await wait(marker) { anchor() != nil }
            let view = try #require(anchor())
            view.scrollToVisible(view.bounds)
            try await Task.sleep(for: .milliseconds(150))
            let area = view.convert(view.bounds, to: nil), target = try #require(view.window)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                target.sendEvent(try #require(NSEvent.mouseEvent(with: type, location: CGPoint(x: min(area.midX, area.minX + 10), y: area.midY),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: target.windowNumber, context: nil,
                    eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)))
            }
        }

        try await press("public.marks.count")
        try await wait("人数统计") { await stub.names().contains("public_count") }
        try await press("public.marks.share")
        try await wait("发布表单") { window.attachedSheet != nil }
        func nickname() -> NSTextField? {
            views(content()).compactMap { $0 as? NSTextField }.first { $0.placeholderString == "公开昵称" }
        }
        try await wait("公开昵称") { nickname() != nil }
        let field = try #require(nickname()), sheet = try #require(window.attachedSheet)
        sheet.makeFirstResponder(field)
        try #require(field.currentEditor() as? NSTextView).insertText("合成读者", replacementRange: NSRange(location: 0, length: 0))
        sheet.makeFirstResponder(nil)
        try await press("public.history.rights")
        try await press("public.history.preview")
        #expect(await !stub.names().contains("publication_publish"))
        let before = await stub.names().filter { $0 == "public_marks" }.count
        try await press("public.history.confirmPublish")
        try await wait("发布后重新读取") { await stub.names().filter { $0 == "public_marks" }.count == before + 1 }
        try await wait("表单关闭") { window.attachedSheet == nil }
        let body = try #require(try await stub.bodies("publication_publish").first)
        #expect(body["anchor"] as? NSDictionary == ["kind": "doc", "id": "d", "rev": 4, "paragraph": 1])
        #expect(body["text"] as? String == "> 第二段\n\n我的看法" && body["nickname"] as? String == "合成读者")
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_SNAPSHOT_DIR"] != nil),
          arguments: ["reader", "loose", "note", "pictures", "square"])
    func capturesPages(_ scene: String) async throws {
        let target = try #require(ProcessInfo.processInfo.environment["SPARK_SNAPSHOT_DIR"])
        let access = #"{"version":1,"workspace":"w","service":"cloud","member":"m","role":"member","paired":false,"continuity":{"version":1,"personal":true}}"#
        let post = Self.receipt.dropLast() + #","pictures":1}"#
        let stub = PublicStub(["capabilities": [.json(access)], "personal_get": [.json(#"{"version":0,"fields":{}}"#)],
                               "reader": [.json(text())], "public_marks": [.json(marks(place: scene == "loose" ? "null" : "1"))],
                               "publication_picture": [.json(Self.pixel), .status(415, "unsupported_picture"), .json(Self.pixel)],
                               "publication_list": [.json(#"{"items":[\#(post)],"next":null}"#)]])
        let link = try link(stub)
        let composer = PublicationComposer()
        let view: AnyView
        switch scene {
        case "note":
            composer.annotate(PublicationDraft(title: "合成文章", text: "> 第二段\n\n我的看法", nickname: "读者", url: "https://example.com/0",
                                               anchor: PublicationAnchor(kind: "doc", id: "d", rev: 4, paragraph: 1), confirmsRights: true))
            composer.showPreview()
            view = AnyView(PublicMarkSheet(composer: composer, link: link) {})
        case "pictures":
            let loaded = try await prepared(["门口.png", "bad.png", "a.png"], stub, link)
            loaded.pick(0, true)
            view = AnyView(PublicationEditor(composer: loaded, link: link, busy: false, failure: .constant(nil), publish: {}).padding().frame(width: 500))
        case "square":
            let workspace = Workspace(local: LocalLibrary(location: try LibraryLocation(WorkflowTests().root()), articles: [], skipped: 0),
                                      defaults: try #require(UserDefaults(suiteName: "SparkPublicMarks-\(UUID())")))
            workspace.services = [link]
            view = AnyView(PublicationHistoryView(workspace: workspace, title: "公共广场", initialService: link.connectionSession, start: .plaza)
                .frame(width: 500, height: 510))
        default: view = AnyView(PersonalSheet(link: link, origin: ReviewOrigin(kind: "doc", id: "d", rev: 4)))
        }
        _ = NSApplication.shared
        let host = NSHostingView(rootView: view.background(Theme.paper).environment(ReaderPreferences(defaults: nil)))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: host.fittingSize), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }
        let last = ["reader": "reader", "loose": "reader", "square": "publication_list"][scene]
        if let last { for _ in 0..<200 where await stub.names().last != last { try await Task.sleep(for: .milliseconds(50)) } }
        try await Task.sleep(for: .milliseconds(400))
        host.layoutSubtreeIfNeeded()
        let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: image)
        let folder = URL(fileURLWithPath: target).appendingPathComponent("PublicMarks", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try #require(image.representation(using: .png, properties: [:])).write(to: folder.appendingPathComponent(scene + ".png"))
    }
}
