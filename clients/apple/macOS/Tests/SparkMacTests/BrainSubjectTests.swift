import Foundation
import SparkCore
import Testing
@testable import SparkMac

struct BrainSubjectTests {
    @MainActor @Test func correctionsAreIsolatedAndReversible() throws {
        let name = "test."+UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName:name))
        defer { prefs.removePersistentDomain(forName:name) }
        let store = BrainSubjectSettings(scope:.init(space:"one",member:"reader"),defaults:prefs)
        let peer = BrainSubjectSettings(scope:.init(space:"one",member:"other"),defaults:prefs)
        let library = BrainSubjectSettings(scope:.init(space:"two",member:"reader"),defaults:prefs)
        try store.set(["研究"],for:"a")
        #expect(try store.load().topics(for:"a",terms:["x"],on:.now) == ["研究"])
        #expect(try peer.load().corrections.isEmpty)
        #expect(try library.load().corrections.isEmpty)
        try store.set([],for:"a")
        #expect(try store.load().corrections["a"] == [])
        try store.set(nil,for:"a")
        #expect(try store.load().corrections["a"] == nil)
    }
}
