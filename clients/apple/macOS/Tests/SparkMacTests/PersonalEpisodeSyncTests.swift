import Foundation
import SparkCore
import Testing
@testable import SparkMac
@testable import SparkMobile

/// The whole way from a phone that collected an episode by itself to a Mac that has it already.
extension PersonalShareTests {
    @Test(arguments: ["marked", "marked in words that the Mac does not have"]) func anEpisodeThatBothCollectedStaysOne(_ what: String) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try put("播客/合成节目/一.md", "---\nspark_id: 11111111-1111-1111-1111-111111111111\ntitle: \"电脑上的题目\"\nkind: \"播客\"\nurl: \"https://www.youtube.com/watch?v=aaaaaaaaaaa\"\n---\n\n## 小结\n\n节目开头讲电网。\n\n## 整理稿\n\n整理好的很多内容。\n")
        let location = try LibraryLocation(folder), phone = root.appendingPathComponent("Phone")
        let defaults = try #require(UserDefaults(suiteName: testSuite("episode-both-" + UUID().uuidString)))
        let share = PersonalShare(store: store, caches: root.appendingPathComponent("Caches"), defaults: defaults, port: 0, load: Self.offline)
        defer { share.turnOff() }
        share.turnOn(location)
        let line = Line()
        let session = MobileSession(store: Keeper(), library: SparkMobile.LocalLibrary(phone), mac: Keeper(), send: { request, certificate, patience in
            if request.url?.lastPathComponent == "note", await line.fails() { throw URLError(.networkConnectionLost) }
            return try await SparkTransport.send(request, certificate, patience)
        }, pause: { _ in try await Task.sleep(for: .milliseconds(50)) })
        session.openLibrary()
        try await pair(share, session)
        let sync = try #require(session.mac), library = try #require(session.library), local = try #require(session.local)
        let feed = Feed(title: "合成节目", kind: "播客", address: "https://example.com/feed", start: 0)
        let own = try #require(try await library.take(FeedItem(title: "手机上的题目", link: "https://youtu.be/aaaaaaaaaaa", text: "节目开头讲电网。只有手机上有的一句。"), of: feed, at: .now))
        let key = ShelfItem.Key(kind: .doc, id: own), entry = try #require(try await library.entry(own))
        let quote = what == "marked" ? "节目开头讲电网。" : "只有手机上有的一句。"
        let text = MarkedText(try await library.text(entry), title: entry.title)
        let passage = try #require(text.passages.indices.first { String(String.UnicodeScalarView(text.texts[$0])).contains("节目开头") })
        local.store.set(.starred, true, of: ShelfItem(kind: .doc, id: own, title: entry.title, rev: 1, updated: 0))
        local.store.change(key) {
            $0.highlights = [Highlight(id: UUID(), section: .body, paragraph: text.passages[passage].paragraph, leaf: text.passages[passage].leaf, start: 0,
                                       seal: PassageSeal(Substring(quote).unicodeScalars[...]), quote: quote, note: "想一想", created: .now, updated: .now)]
        }
        for _ in 0..<4 { await settle(sync) }
        let all = try await library.all().filter { !$0.archived }
        let handed = what == "marked"
        #expect(all.count == (handed ? 1 : 2) && all.contains { $0.id == own } == !handed)
        let kept = try #require(all.first { handed || $0.id == own }), record = local.store.record(.init(kind: .doc, id: kept.id))
        #expect(record.starred?.value == true && record.highlights.map({ $0.note }) == ["想一想"])
        let files = try FileManager.default.subpathsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".md") }
        #expect(files == ["播客/合成节目/一.md"])
    }
}

extension PersonalShareTests {
    // A link that was shared with a few words: the Mac has the episode, and the words are nowhere but on the phone.
    @Test(arguments: ["", "下次讲给同事听。"], [false, true]) func wordsBesideASharedLinkAreNotThrownAway(_ remark: String, isPage: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try put("播客/合成节目/一.md", "---\nspark_id: 11111111-1111-1111-1111-111111111111\ntitle: \"电脑上的题目\"\nkind: \"播客\"\nurl: \"https://www.youtube.com/watch?v=aaaaaaaaaaa\"\n---\n\n## 小结\n\n节目开头讲电网。\n\n## 整理稿\n\n整理好的很多内容。\n")
        let location = try LibraryLocation(folder), phone = root.appendingPathComponent("Phone")
        let defaults = try #require(UserDefaults(suiteName: testSuite("episode-word-" + UUID().uuidString)))
        let share = PersonalShare(store: store, caches: root.appendingPathComponent("Caches"), defaults: defaults, port: 0, load: Self.offline)
        defer { share.turnOff() }
        share.turnOn(location)
        let session = MobileSession(store: Keeper(), library: SparkMobile.LocalLibrary(phone), mac: Keeper(),
                                    send: { try await SparkTransport.send($0, $1, $2) }, pause: { _ in try await Task.sleep(for: .milliseconds(50)) })
        session.openLibrary()
        try await pair(share, session)
        let sync = try #require(session.mac), library = try #require(session.library)
        var item = InboxItem(title: "手机上的题目", address: "https://youtu.be/aaaaaaaaaaa", remark: remark)
        item.markEpisode(source: "合成节目", learning: false)
        // From the share sheet of a page the link stands first and the words after it.
        if isPage { item.visibleKind = .link }
        let own = try await library.collect(item, files: [])
        for _ in 0..<4 { await settle(sync) }
        let all = try await library.all().filter { !$0.archived }
        #expect(all.contains { $0.id == own } == !remark.isEmpty)
        if !remark.isEmpty {
            let kept = try #require(all.first { $0.id == own })
            #expect(try await library.text(kept).contains(remark))
        }
    }
}

/// The connection breaks once, when the marks are on their way.
private actor Line {
    private var broken = false
    func fails() -> Bool {
        defer { broken = true }
        return !broken
    }
}
