import Foundation
import Testing
@testable import SparkMobile

struct BatchTaskTests {
    private let seen = BatchTask.Conditions(library: "L1", episodeModel: "router · a", articleModel: "router · b")

    private func item(_ number: Int) -> BatchTask.Item {
        .init(link: "https://example.com/\(number)", title: "合成 \(number)", kind: "信息", source: "合成来源")
    }

    private func submit(_ request: String = UUID().uuidString, count: Int = 11) -> BatchTask.Submit {
        .init(request: request, action: .process, conditions: seen, items: (0..<count).map(item))
    }

    @Test func aPhoneDoesTenAndAnIPadThirtyItself() {
        #expect(!BatchLimit.isLarge(10, on: .phone) && BatchLimit.isLarge(11, on: .phone))
        #expect(!BatchLimit.isLarge(30, on: .pad) && BatchLimit.isLarge(31, on: .pad))
    }

    @Test func onlyWebAddressesThatAreNoKeyAreHandedOver() {
        #expect(submit().isValid)
        #expect(!BatchTask.Item(link: "file:///etc/hosts", title: "a", kind: "信息", source: "b").isValid)
        #expect(!BatchTask.Item(link: "https://example.com/feed?token=abc", title: "a", kind: "播客", source: "b").isValid)
        #expect(!BatchTask.Item(link: "https://youtu.be/x", title: "a", kind: "播客", source: "b", video: "../../x").isValid)
        var twice = submit(); twice.items.append(twice.items[0])
        #expect(!twice.isValid)
        #expect(!submit(count: BatchTask.most + 1).isValid)
        var without = submit(); without.conditions.articleModel = ""
        #expect(!without.isValid)
        without.action = .collect
        #expect(without.isValid)
    }

    @Test func theAddressOfASoundFileDoesNotTravel() {
        let mark = BatchTask.Item.mark(ofSound: "https://cdn.example/lex_ai_synthetic_episode_name_2027.mp3?token=abc")
        let one = BatchTask.Item(link: "https://example.com/feed", title: "a", kind: "播客", source: "b", audio: mark, feed: "https://example.com/feed")
        #expect(one.isValid)
        #expect(!BatchTask.Item(link: "https://example.com/feed", title: "a", kind: "播客", source: "b", audio: "https://cdn.example/a.mp3", feed: "https://example.com/feed").isValid)
        // Episodes of a show that share one page are still different ones.
        #expect(one.id != BatchTask.Item(link: one.link, title: "a", kind: "播客", source: "b", audio: BatchTask.Item.mark(ofSound: "x"), feed: one.feed).id)
    }

    @Test func aBatchWaitsUntilTheSameMacShowsTheSameModels() {
        var outbox = BatchOutbox()
        let one = submit()
        outbox.add(one, to: .mac, peer: "mac-A", at: .now)
        outbox.add(one, to: .mac, peer: "mac-A", at: .now)
        #expect(outbox.entries.count == 1)
        #expect(outbox.due(destination: .mac, peer: "mac-A", conditions: seen) == [one])
        // Not yet said to be received, so it goes again after a lost reply, with the same number.
        #expect(outbox.due(destination: .mac, peer: "mac-A", conditions: seen) == [one])
        outbox.sent(one.request)
        #expect(outbox.due(destination: .mac, peer: "mac-A", conditions: seen).isEmpty)
        #expect(outbox.open(destination: .mac, peer: "mac-A") == [one.request])
        #expect(outbox.open(destination: .mac, peer: "mac-B").isEmpty)
        outbox.take([.init(request: one.request, waiting: 0, done: 10, failed: 1, note: "一项没有取到")])
        #expect(outbox.entries[0].state == .done && outbox.entries[0].done == 10 && outbox.entries[0].failed == 1)
    }

    @Test func oneThatTheMacNoLongerKnowsDoesNotSeemToGoOn() {
        var outbox = BatchOutbox()
        let one = submit()
        outbox.add(one, to: .mac, peer: "mac-A", at: .now)
        outbox.sent(one.request)
        outbox.take([], asked: [one.request])
        #expect(outbox.entries[0].state == .held && outbox.entries[0].note != nil)
    }

    @Test func anotherPairingHoldsWhatWentAndStoppingWaitsForTheMac() {
        var outbox = BatchOutbox()
        let one = submit()
        outbox.add(one, to: .mac, peer: "mac-A", at: .now)
        outbox.sent(one.request)
        outbox.lose(destination: .mac, peer: "mac-A-again")
        #expect(outbox.entries[0].state == .held && outbox.entries[0].note != nil)
        // Told to stop over the new pairing at once, not only after the person confirms.
        #expect(outbox.toStop() == [one.request])
        outbox.confirm(one.request, peer: "mac-A-again", conditions: one.conditions, as: UUID().uuidString)
        // The old request is to be dropped, so that it does not go on beside the new one.
        #expect(outbox.toStop() == [one.request])
        let new = outbox.entries[0].id
        outbox.stop(new)
        #expect(outbox.due(destination: .mac, peer: "mac-A-again", conditions: one.conditions).isEmpty)
        #expect(Set(outbox.toStop()) == [one.request, new])
        outbox.stopped(outbox.toStop())
        #expect(outbox.entries.isEmpty && outbox.toStop().isEmpty)
    }

    @Test @MainActor func aSoundIsNotTakenForAnotherOfTheSameName() {
        func sound(_ audio: String?, day: Int?) -> MacSync.Sound { .init(audio: audio, title: "第一期", source: "合成节目", published: day.map { $0 * 86400 }) }
        let old = sound("https://example.com/1.mp3", day: 10)
        #expect(MacSync.isSameSound(old, sound("https://example.com/1.mp3", day: nil)))
        #expect(!MacSync.isSameSound(old, sound("https://example.com/2.mp3", day: 10)))
        #expect(MacSync.isSameSound(old, sound(nil, day: 10)) && !MacSync.isSameSound(old, sound(nil, day: 11)))
        #expect(!MacSync.isSameSound(old, sound(nil, day: nil)))
    }

    @Test func aRetryTheMacCannotFindDoesNotLockTheBatch() {
        var outbox = BatchOutbox()
        let one = submit()
        outbox.add(one, to: .mac, peer: "mac-A", at: .now)
        outbox.sent(one.request)
        outbox.take([.init(request: one.request, waiting: 0, done: 0, failed: 1)])
        outbox.retry(one.request)
        #expect(outbox.toRetry(destination: .mac, peer: "mac-A") == [one.request])
        outbox.take([], asked: [one.request])
        let new = UUID().uuidString
        outbox.confirm(one.request, peer: "mac-A", conditions: one.conditions, as: new)
        #expect(outbox.toRetry(destination: .mac, peer: "mac-A").isEmpty)
        #expect(outbox.due(destination: .mac, peer: "mac-A", conditions: one.conditions).map(\.request) == [new])
    }

    @Test func anotherMacOrAnotherModelHoldsTheBatch() {
        var other = seen
        other.articleModel = "router · dearer"
        for (peer, now) in [("mac-B", seen), ("mac-A", other)] {
            var outbox = BatchOutbox()
            outbox.add(submit(), to: .mac, peer: "mac-A", at: .now)
            #expect(outbox.due(destination: .mac, peer: peer, conditions: now).isEmpty)
            #expect(outbox.entries[0].state == .held && outbox.entries[0].note != nil)
        }
    }

    @Test func aHeldBatchGoesAgainUnderANewNumber() throws {
        var outbox = BatchOutbox(), other = seen
        other.episodeModel = "router · c"
        let one = submit()
        outbox.add(one, to: .mac, peer: "mac-A", at: .now)
        outbox.sent(one.request)
        outbox.take([.init(request: one.request, waiting: 3, done: 8, failed: 0, note: "模型变了", isHeld: true)])
        #expect(outbox.entries[0].state == .held)
        let next = UUID().uuidString
        outbox.confirm(one.request, peer: "mac-A", conditions: other, as: next)
        let due = outbox.due(destination: .mac, peer: "mac-A", conditions: other)
        #expect(due.map(\.request) == [next] && due.first?.items == one.items)
        // What is kept on the device is read back as it was.
        let kept = try JSONDecoder().decode(BatchOutbox.self, from: JSONEncoder().encode(outbox))
        #expect(kept == outbox)
    }
}
