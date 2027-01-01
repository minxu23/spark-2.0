import Foundation
import SparkCore
import Testing
@testable import SparkMobile

/// The rules in `contracts/formats/sync-cases.json`, which the Android app has to pass too.
@MainActor @Suite struct SyncCasesTests {
    private struct Cases: Decodable {
        struct Known: Decodable { let text: String, isCurrent: Bool }
        /// `ledger` is what became of the notes about earlier syncs: kept, lost or damaged. Without `held` either answer will do.
        struct Text: Decodable {
            let name, start, phone: String
            let ledger, onMac, onPhone, mac: String?
            let trashedOnMac, trashedOnPhone, archived, held: Bool?
            let known: Known?
            let beside: [String]?
        }
        struct Look: Decodable, Equatable {
            var tags: [String]?, starred: Bool?, reflection: String?
            var plain: Look { .init(tags: (tags ?? []).sorted(), starred: starred ?? false, reflection: reflection ?? "") }
        }
        struct Sent: Decodable, Equatable {
            var tagged, untagged: [String]?, starred: Bool?, reflection: String?
            var plain: Sent { .init(tagged: tagged ?? [], untagged: untagged ?? [], starred: starred, reflection: reflection) }
        }
        struct Marks: Decodable { let name: String, start: Look, onMac, onPhone: Look?, phone: Look, sent: Sent }
        struct Item: Decodable { let title, link, text: String, published: Int? }
        struct There: Decodable { let title, link, body: String, published: Int? }
        struct Same: Decodable { let name: String, here: [Item], there: There, twin: Int? }
        struct Place: Decodable { let fraction: Double, updated: Int64, pending: Bool? }
        struct Progress: Decodable { let name: String, supports: Bool?, onMac, onPhone, phone, sent: Place? }
        struct Quote: Decodable { let name, quote, note: String, nth, count, paragraph: Int, texts: [String] }
        let texts: [Text], marks: [Marks], same: [Same], reading: [Progress], quotes: [Quote]
    }

    private let cases: Cases
    private let id = PhoneCopy.name("甲")

    init() throws {
        let root = URL(filePath: #filePath).pathComponents.dropLast(6).joined(separator: "/")
        cases = try JSONDecoder().decode(Cases.self, from: Data(contentsOf: URL(filePath: root + "/contracts/formats/sync-cases.json")))
    }

    private func copy(_ body: String) -> PhoneCopy.Article {
        var copy = PhoneCopy.Article()
        (copy.key, copy.title, copy.category, copy.body) = ("甲", "合成文章", "剪藏", body)
        (copy.created, copy.updated) = (Date(timeIntervalSince1970: 1_790_000_000), Date(timeIntervalSince1970: 1_790_000_000))
        return copy
    }

    private func session(_ root: URL, _ mac: FakeMac) -> MobileSession {
        let route = try! ServiceRoute(addresses: [URL(string: "https://synthetic.local:18764")!], certificate: FakeService.certificate)
        let session = MobileSession(store: MemoryStore(), library: LocalLibrary(root), mac: MemoryStore(.init(service: .personal, route: route, token: "phone")), send: mac.send,
                                    pause: { _ in try await Task.sleep(for: .milliseconds(5)) })
        session.openLibrary()
        return session
    }

    private func folder() -> URL { FileManager.default.temporaryDirectory.appending(path: "SparkSyncCases-" + UUID().uuidString) }

    @Test func texts() async throws {
        for one in cases.texts {
            let root = folder(), mac = FakeMac(), id = id, start = copy(one.start)
            defer { try? FileManager.default.removeItem(at: root) }
            await mac.set { ($0.takes, $0.keepsBoth, $0.copies[id]) = (true, true, start) }
            var session = session(root, mac)
            await session.mac?.run()
            let library = try #require(session.library)
            await mac.set { $0.down = true }
            if let text = one.onPhone { _ = try await library.rewrite(id, one.start, to: text) }
            if one.trashedOnPhone == true { try await library.setArchived(id, true) }
            let changed = one.onMac.map(copy)
            let known = one.known.map { known in
                MacShare.Known(content: MacShare.Article(copy(known.text), id: id, text: "", left: []).known.content, files: MacShare.Article(copy(known.text), id: id, text: "", left: []).known.files, isCurrent: known.isCurrent)
            }
            await mac.set { mac in
                mac.down = false
                if let changed { mac.copies[id] = changed }
                if one.trashedOnMac == true { (mac.copies[id], mac.gone) = (nil, [id]) }
                if let known { mac.known[id] = known }
            }
            let ledger = root.appending(path: "Mac/pairs.json")
            switch one.ledger {
            case "lost": try FileManager.default.removeItem(at: ledger)
            case "damaged": try Data("{".utf8).write(to: ledger)
            default: break
            }
            if one.ledger != nil { session = self.session(root, mac) }
            for _ in 0..<3 { await session.mac?.run() }
            #expect(try await session.library?.whole(id)?.body == one.phone, "\(one.name)")
            #expect(try await session.library?.entry(id)?.archived == (one.archived ?? false), "\(one.name)")
            #expect(await mac.copies[id]?.body == one.mac, "\(one.name)")
            #expect(await mac.beside == one.beside ?? [], "\(one.name)")
            if let held = one.held { #expect(session.mac?.held.map(\.id) == (held ? [id] : []), "\(one.name)") }
            // A phone may ask for pairing again when its notes are damaged, or compare everything anew.
            if one.ledger != "damaged" { #expect(session.mac?.problem == nil, "\(one.name)") }
        }
    }

    @Test func marks() async throws {
        func state(_ look: Cases.Look) -> MacShare.State {
            var state = MacShare.State()
            (state.tags, state.starred, state.reflection) = (look.tags ?? [], look.starred ?? false, look.reflection ?? "")
            return state
        }
        for one in cases.marks {
            let root = folder(), mac = FakeMac(), id = id, article = copy("正文。"), start = state(one.start)
            defer { try? FileManager.default.removeItem(at: root) }
            await mac.set { ($0.takes, $0.copies[id], $0.states[id]) = (true, article, start) }
            let session = session(root, mac), store = try #require(session.local).store, key = ShelfItem.Key(kind: .doc, id: id)
            await session.mac?.run()
            await mac.set { $0.down = true }
            if let look = one.onPhone?.plain {
                store.change(key) { record in
                    record.setTags(look.tags!)
                    record.reflection = look.reflection!
                    if (record.starred?.value == true) != look.starred! { record.starred = LocalFlag(value: look.starred!, was: !look.starred!) }
                }
            }
            let there = one.onMac.map(state)
            await mac.set { mac in
                mac.down = false
                if let there { mac.states[id] = there }
            }
            await session.mac?.run()
            let record = store.record(key), notes = await mac.notes
            #expect(Cases.Look(tags: record.tags.sorted(), starred: record.starred?.value == true, reflection: record.reflection) == one.phone.plain, "\(one.name)")
            #expect(Cases.Sent(tagged: notes.flatMap(\.tagged).sorted(), untagged: notes.flatMap(\.untagged).sorted(), starred: notes.compactMap(\.starred).first,
                               reflection: notes.compactMap(\.reflection).first?.new) == one.sent.plain, "\(one.name)")
        }
    }

    @Test func reading() async throws {
        func place(_ place: Cases.Place?) -> MacShare.Reading? { place.map { .init(fraction: $0.fraction, updated: $0.updated) } }
        for one in cases.reading {
            let root = folder(), mac = FakeMac(), id = id, article = copy("正文。"), there = place(one.onMac)
            defer { try? FileManager.default.removeItem(at: root) }
            await mac.set { ($0.takes, $0.supportsReading, $0.copies[id]) = (true, one.supports ?? true, article) }
            let session = session(root, mac), store = try #require(session.local).store, key = ShelfItem.Key(kind: .doc, id: id)
            await session.mac?.run()
            if let here = one.onPhone {
                store.change(key) { record in
                    record.personalReading = place(here)
                    record.pendingReading = here.pending == true ? true : nil
                }
            }
            await mac.set { $0.states[id, default: .init()].reading = there }
            await session.mac?.run()
            #expect(store.record(key).personalReading == place(one.phone), "\(one.name)")
            #expect(await mac.changes.compactMap(\.reading) == [place(one.sent)].compactMap { $0 }, "\(one.name)")
        }
    }

    @Test func quotes() async throws {
        for one in cases.quotes {
            let root = folder(), mac = FakeMac(), id = id
            defer { try? FileManager.default.removeItem(at: root) }
            var state = MacShare.State()
            state.marks = [.init(key: "m", quote: one.quote, nth: one.nth, count: one.count, note: one.note)]
            let marked = state
            await mac.set { ($0.takes, $0.states[id]) = (true, marked) }
            let session = session(root, mac), store = try #require(session.local).store
            for (number, text) in one.texts.enumerated() {
                let copy = copy(text)
                await mac.set { $0.copies[id] = copy }
                // Twice: a mark that found no place must not count as taken away in the next round.
                for _ in 0..<2 { await session.mac?.run() }
                let found = store.record(.init(kind: .doc, id: id)).highlights, isLast = number == one.texts.count - 1
                #expect(found.map(\.note) == (isLast ? [one.note] : []), "\(one.name)")
                #expect(found.map(\.paragraph) == (isLast ? [one.paragraph] : []), "\(one.name)")
            }
            #expect(await mac.notes.isEmpty, "\(one.name)")
        }
    }

    @Test func same() async throws {
        for one in cases.same {
            let root = folder(), library = LocalLibrary(root)
            defer { try? FileManager.default.removeItem(at: root) }
            let feed = Feed(title: "合成订阅", kind: "信息", address: "https://a.example/feed", start: 0)
            var ids = [String]()
            for item in one.here {
                let published = item.published.map { Date(timeIntervalSince1970: Double($0)) }
                ids.append(try #require(try await library.take(FeedItem(title: item.title, link: item.link, text: item.text, published: published, key: item.title, hasOwnLink: false), of: feed, at: .now), "\(one.name)"))
            }
            var copy = PhoneCopy.Article()
            (copy.key, copy.title, copy.category, copy.body, copy.link) = ("甲", one.there.title, "信息", one.there.body, one.there.link)
            (copy.created, copy.updated) = (Date(timeIntervalSince1970: 1_790_000_000), Date(timeIntervalSince1970: 1_790_000_000))
            copy.published = one.there.published.map { Date(timeIntervalSince1970: Double($0)) }
            let found = try await library.twin(of: MacShare.Article(copy, id: id, text: "t", left: []))
            #expect(found?.id == one.twin.map { ids[$0] }, "\(one.name)")
        }
    }
}
