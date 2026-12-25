import AppKit
import Testing
@testable import SparkMac

@MainActor
struct PodcastReaderPreferencesTests {
    @Test func wenKaiDefaultDoesNotOverrideSavedBody() throws {
        let defaults = try #require(UserDefaults(suiteName: testSuite("SparkMacTests." + UUID().uuidString)))
        let fresh = ReaderPreferences(defaults: defaults)
        #expect(fresh.readingLayout(podcast: true).body == "LXGWWenKai-Regular")
        #expect(fresh.readingLayout(podcast: false).body == "LXGWWenKai-Regular")
        #expect(fresh.readingLayout(podcast: false).heading == "system")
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
        #expect(preferences.readingLayout(podcast: true).width == 840)
        #expect(preferences.readingLayout(podcast: true).heading == "system")

        preferences.setSize(19)
        #expect(preferences.readingLayout(podcast: true).width == 840)
        preferences.setWidth(666)
        let reloaded = ReaderPreferences(defaults: defaults)
        #expect(reloaded.readingLayout(podcast: true).size == 19)
        #expect(reloaded.readingLayout(podcast: true).width == 666)

        reloaded.reset()
        let reset = ReaderPreferences(defaults: defaults)
        #expect(reset.readingLayout(podcast: true).size == 18)
        #expect(reset.readingLayout(podcast: true).width == 840)
        #expect(reset.readingLayout(podcast: false).size == 19)
        #expect(reset.readingLayout(podcast: false).width == 840)
    }

    @Test func keepsLegacyCustomValuesAndUsesNewDefaultForUnmarkedWidth() throws {
        let defaults = try #require(UserDefaults(suiteName: testSuite("SparkMacTests." + UUID().uuidString)))
        let legacy = ReaderPreferences.Layout(body: "system", size: 23, line: 1.7, width: 666, revision: nil)
        defaults.set(try JSONEncoder().encode(legacy), forKey: "demo.reader.layout.v1")
        let prefs = ReaderPreferences(defaults: defaults)
        let style = prefs.readingLayout(podcast: true)
        #expect(style.size == 23)
        #expect(style.width == 840)
        #expect(style.body == "system")
        #expect(style.line == 1.7)
    }

    @Test func savedStandardFacesFollowTheNewOnesAndChosenOnesStay() throws {
        for (chosen, expected) in [(false, ["system", "LXGWWenKai-Regular"]), (true, ["STSongti-SC-Regular", "STSongti-SC-Regular"])] {
            let defaults = try #require(UserDefaults(suiteName: testSuite("SparkMacTests." + UUID().uuidString)))
            let saved = ReaderPreferences.Layout(heading: "STSongti-SC-Regular", explicitHeading: chosen,
                                                 body: "STSongti-SC-Regular", explicitBody: chosen, revision: 2)
            defaults.set(try JSONEncoder().encode(saved), forKey: "demo.reader.layout.v1")
            let layout = ReaderPreferences(defaults: defaults).layout
            #expect([layout.heading, layout.body] == expected)
        }
    }

    @Test(arguments: ["Georgia-Bold", "Georgia-Italic"]) func chineseBesideGeorgiaIsNotSetInSongti(name: String) {
        let font = NSFont.latinSerif(name, 20)
        #expect(font.fontName == name)
        let chinese = CTFontCreateForString(font, "总" as CFString, CFRange(location: 0, length: 1))
        #expect((CTFontCopyPostScriptName(chinese) as String).hasPrefix("PingFang"))
    }

    @Test func keepsExplicitSizeFromLegacyStandaloneSetting() throws {
        let defaults = try #require(UserDefaults(suiteName: testSuite("SparkMacTests." + UUID().uuidString)))
        defaults.set(19.0, forKey: "demo.readingFontSize")
        #expect(ReaderPreferences(defaults: defaults).readingLayout(podcast: true).size == 19)
    }

    @Test func onlyTheOldStandardWidthMovesToTheNewOne() throws {
        for (old, expected) in [(666.0, 840.0), (540, 540), (820, 820)] {
            let defaults = try #require(UserDefaults(suiteName: testSuite("SparkMacTests." + UUID().uuidString)))
            let saved = ReaderPreferences.Layout(width: old, explicitWidth: true, revision: nil)
            defaults.set(try JSONEncoder().encode(saved), forKey: "demo.reader.layout.v1")
            let prefs = ReaderPreferences(defaults: defaults)
            #expect(prefs.layout.width == expected)
            prefs.setWidth(666)
            #expect(ReaderPreferences(defaults: defaults).layout.width == 666)
        }
    }
}
