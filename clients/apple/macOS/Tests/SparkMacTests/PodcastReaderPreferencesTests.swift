import Foundation
import Testing
@testable import SparkMac

@MainActor
struct PodcastReaderPreferencesTests {
    @Test func wenKaiDefaultDoesNotOverrideSavedBody() throws {
        let defaults = try #require(UserDefaults(suiteName: testSuite("SparkMacTests." + UUID().uuidString)))
        let fresh = ReaderPreferences(defaults: defaults)
        #expect(fresh.readingLayout(podcast: true).body == "LXGWWenKai-Regular")
        #expect(fresh.readingLayout(podcast: false).body == "STSongti-SC-Regular")
        fresh.setBody("STSongti-SC-Regular")
        let saved = ReaderPreferences(defaults: defaults)
        #expect(saved.readingLayout(podcast: true).body == "STSongti-SC-Regular")
        saved.reset()
        #expect(saved.readingLayout(podcast: true).body == "LXGWWenKai-Regular")
    }

    @Test func explicitLegacyDefaultValuesSurviveReloadAndResetRestoresPodcastDefaults() throws {
        let defaults = try #require(UserDefaults(suiteName: testSuite("SparkMacTests." + UUID().uuidString)))
        let preferences = ReaderPreferences(defaults: defaults)
        #expect(preferences.readingLayout(podcast: true).size == 18)
        #expect(preferences.readingLayout(podcast: true).width == 754)
        #expect(preferences.readingLayout(podcast: true).heading == "system")

        preferences.setSize(19)
        #expect(preferences.readingLayout(podcast: true).width == 754)
        preferences.setWidth(666)
        let reloaded = ReaderPreferences(defaults: defaults)
        #expect(reloaded.readingLayout(podcast: true).size == 19)
        #expect(reloaded.readingLayout(podcast: true).width == 666)

        reloaded.reset()
        let reset = ReaderPreferences(defaults: defaults)
        #expect(reset.readingLayout(podcast: true).size == 18)
        #expect(reset.readingLayout(podcast: true).width == 754)
        #expect(reset.readingLayout(podcast: false).size == 19)
        #expect(reset.readingLayout(podcast: false).width == 666)
    }

    @Test func keepsLegacyCustomValuesAndUsesNewDefaultForUnmarkedWidth() throws {
        let defaults = try #require(UserDefaults(suiteName: testSuite("SparkMacTests." + UUID().uuidString)))
        let legacy = ReaderPreferences.Layout(body: "system", size: 23, line: 1.7)
        defaults.set(try JSONEncoder().encode(legacy), forKey: "demo.reader.layout.v1")
        let prefs = ReaderPreferences(defaults: defaults)
        let style = prefs.readingLayout(podcast: true)
        #expect(style.size == 23)
        #expect(style.width == 754)
        #expect(style.body == "system")
        #expect(style.line == 1.7)
    }

    @Test func keepsExplicitSizeFromLegacyStandaloneSetting() throws {
        let defaults = try #require(UserDefaults(suiteName: testSuite("SparkMacTests." + UUID().uuidString)))
        defaults.set(19.0, forKey: "demo.readingFontSize")
        #expect(ReaderPreferences(defaults: defaults).readingLayout(podcast: true).size == 19)
    }
}
