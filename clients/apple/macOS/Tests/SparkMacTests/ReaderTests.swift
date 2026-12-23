import Testing
import Foundation
import AppKit
import SwiftUI
@testable import SparkMac

@MainActor struct ReaderTests {
    @Test func blueThemeByAppearance() throws {
        let prefs = ReaderPreferences(defaults: nil)
        func rgb(_ color: Color, _ scheme: ColorScheme) -> Int {
            var values = EnvironmentValues()
            values.colorScheme = scheme
            let resolved = color.resolve(in: values)
            return [resolved.red, resolved.green, resolved.blue].reduce(0) {
                ($0 << 8) | Int(($1 * 255).rounded())
            }
        }
        let colors = [prefs.signal, prefs.accent, prefs.control, Theme.onControl]
        #expect(colors.map { rgb($0, .light) } == [0x155BD7, 0x1A4394, 0x076AEB, 0xFFFFFF])
        #expect(colors.map { rgb($0, .dark) } == [0x779CE0, 0x8DAEF0, 0x6D93D8, 0x202227])
        let surfaces = [Theme.paper, Theme.sidebar, Theme.soft, Theme.ink, Theme.muted, Theme.rule, Theme.mark]
        #expect(surfaces.map { rgb($0, .light) } == [0xF0EEE9, 0xE6E4DE, 0xFBFAF6, 0x292A28, 0x64635E, 0xD9D7D2, 0xF4DFAD])
        prefs.green = true
        #expect(rgb(prefs.signal, .light) == 0x006E48)
        #expect(rgb(prefs.signal, .dark) == 0x74DEB1)
    }

    @Test func readingAndDiscussion() {
        let model = Workspace()
        model.todayCategory = "会议"
        model.open(model.evidence, paragraph: 1)
        model.back()
        #expect(model.progress["grid"] == 63)
        #expect(model.updates.map(\.id) == ["grid"])
        model.open(model.evidence)
        model.recordReading(model.evidence, paragraph: 2, percent: 80)
        model.recordReading(model.evidence, paragraph: 1, percent: 35)
        #expect(model.progress["grid"] == 80)
        #expect(model.readPositions["grid"] == 1)
        model.back()
        model.assistantDraft = "未发出的草稿"
        model.resumeDiscussion()
        #expect(model.discussionDraft == model.previousQuestion)
        model.back()
        #expect(model.route.space == .today)
        #expect(model.discussionDraft == "未发出的草稿")
    }

    @Test func unifiedShelf() {
        let model = Workspace()
        model.go(.library)
        #expect(model.shelfItems.count == 10)
        model.shelfQuery = "机柜"
        model.place = "Spark Team"
        #expect(model.shelfItems.map(\.id) == ["grid"])
        model.toggleMaterial(model.evidence)
        model.place = "本机"
        #expect(model.shelfItems.map(\.id) == ["brief", "clip"])
        model.place = "云端"
        #expect(model.shelfItems.isEmpty)
        #expect(model.selectedMaterials.map(\.id) == ["grid"])
        model.saveReport("示例")
        #expect(model.reportSources["report-1"]?.map(\.id) == ["grid"])
        #expect(ToolbarIcon.icons["书架"] != nil)
    }

    @Test func dailyBrief() {
        let model = Workspace()
        let brief = Article.samples[0]
        #expect(BriefStory.items.count == 3)
        #expect(BriefStory.items.flatMap(\.sources).allSatisfy { id in model.articles.contains { $0.id == id } })
        model.open(brief, paragraph: 1)
        model.open(Article.samples[2])
        model.back()
        #expect(model.selected?.id == "brief")
        #expect(model.route.paragraph == 1)
        #expect(!model.briefRead)
        model.recordReading(brief, paragraph: 2, percent: 100)
        #expect(model.briefRead)
        #expect(model.resumeArticle.id == "grid")
        model.finishBrief()
        #expect(model.route == Destination(space: .today))
        #expect(!model.canGoBack)
        #expect(!Workspace(quietDay: true).shelfItems.contains { $0.id == "brief" })
        let prefs = ReaderPreferences(defaults: nil)
        #expect(prefs.briefHeading == "PingFangSC-Regular")
        prefs.layout.heading = "SourceHanSansCN-Medium"
        #expect(prefs.briefHeading == prefs.layout.heading)
    }

    @Test func preferences() throws {
        let defaults = try #require(UserDefaults(suiteName: testSuite("SparkMacTests." + UUID().uuidString)))
        defaults.set(22.0, forKey: "demo.readingFontSize")
        let prefs = ReaderPreferences(defaults: defaults)
        #expect(prefs.layout.size == 22)
        #expect(prefs.faces.contains { $0.id == "LXGWWenKai-Regular" })
        #expect(prefs.faces.contains { $0.id == "SourceHanSansCN-Medium" })
        prefs.layout.heading = "SourceHanSansCN-Medium"
        prefs.layout.body = "LXGWWenKai-Regular"
        prefs.layout.width = 630
        prefs.layout.line = 1.7
        prefs.layout.justified = true
        prefs.layout.split = true
        prefs.green = true
        let reloaded = ReaderPreferences(defaults: defaults)
        #expect(reloaded.layout == prefs.layout)
        reloaded.reset()
        #expect(reloaded.layout == ReaderPreferences.Layout())
        #expect(reloaded.green)
    }

    @Test func temporaryFontDoesNotReplaceSavedFont() throws {
        let url = URL(fileURLWithPath: "/System/Library/Fonts/Supplemental/Arial.ttf")
        try #require(FileManager.default.fileExists(atPath: url.path))
        let defaults = try #require(UserDefaults(suiteName: testSuite("SparkMacTests." + UUID().uuidString)))
        let prefs = ReaderPreferences(defaults: defaults)
        prefs.layout.heading = "SourceHanSansCN-Medium"
        prefs.layout.body = "LXGWWenKai-Regular"
        let font = try prefs.addFont(url)
        prefs.layout.heading = font
        prefs.layout.body = font
        #expect(prefs.usesTemporaryFont)
        prefs.layout.size = 21
        let restored = ReaderPreferences(defaults: defaults)
        #expect(restored.layout.heading == "SourceHanSansCN-Medium")
        #expect(restored.layout.body == "LXGWWenKai-Regular")
        #expect(restored.layout.size == 21)
        let count = prefs.faces.count
        #expect(try prefs.addFont(url) == font)
        #expect(prefs.faces.count == count)
        #expect(throws: CocoaError.self) { try prefs.addFont(URL(fileURLWithPath: #filePath)) }
    }

    @Test func profilePreviewAndReadingHistory() {
        let workspace = Workspace()
        workspace.go(.profile)
        workspace.open(workspace.evidence)
        workspace.back()
        #expect(workspace.route == Destination(space: .profile))
        workspace.go(.library)
        workspace.open(workspace.evidence, paragraph: 1)
        workspace.open(Article.podcast)
        workspace.back()
        #expect(workspace.selected?.id == workspace.evidence.id)
        #expect(workspace.route.paragraph == 1)
    }
}
