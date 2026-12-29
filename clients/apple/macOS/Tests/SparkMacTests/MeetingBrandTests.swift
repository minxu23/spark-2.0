import Foundation
import Testing
@testable import SparkMac

@MainActor struct MeetingBrandTests {
    private func summary(_ body: String, _ name: String = "ExampleConf") -> Article {
        var note = Article(id: "local:会议/\(name) 2026/大会总结.md", kind: "会议", source: name,
                           title: "大会总结", summary: "", sections: [])
        note.documents = [.init(path: "会议/\(name) 2026/大会总结.md", markdown: body)]
        note.meta.agendaOrder = 0
        return note
    }

    @Test func summaryAddresses() {
        for line in ["[大会官网](https://exampleconf.org/)", "- **会议官网**：[官网](https://exampleconf.org/)",
                     "official_url: \"https://exampleconf.org/\"", "官网：https://exampleconf.org/。", "| 大会议程 | https://exampleconf.org/ |",
                     "https://exampleconf.org/", "网址：https://exampleconf.org/"] {
            #expect(MeetingBrandSource.summary(summary(line))?.site.host == "exampleconf.org")
        }
        for line in ["[赞助商官网](https://sponsor.org)", "参考文献：https://other.org", "官网：https://youtube.com/test",
                     "网址：https://other.org/", "https://press.exampleconf.org/",
                     "官网：http://exampleconf.org", "官网：https://private.local/", "官网：https://127.0.0.1",
                     "官网：https://exampleconf.org/?auth=private", "官网：https://exampleconf.org:8080",
                     "官网：https://exampleconf.org\n会议官网：https://second.org"] {
            #expect(MeetingBrandSource.summary(summary(line)) == nil)
        }
        var note = summary("")
        note.meta.feedSource = "https://press.example.org/2026"
        #expect(MeetingBrandSource.summary(note) == nil)
        note.meta.feedSource = "https://www.exampleconf.org/2026"
        #expect(MeetingBrandSource.summary(note)?.site.path == "/2026")
    }

    @Test func approvedToneCurve() {
        let pairs: [UInt32: UInt32] = [0x8DC63F:0x588021, 0xFBBE24:0x946E0F, 0x1A73E8:0x1F72DE,
            0x00A071:0x0D8561, 0xFF6600:0xBD5713, 0x2D2D86:0x6868D5, 0xFA500F:0xCD4714,
            0x3E1B1B:0xC44D4D, 0x68448B:0x915CC4, 0x393C4F:0x646FB7]
        for (raw, result) in pairs { #expect(MeetingBrandSource.adjusted(raw) == result) }
        #expect(MeetingBrandSource.adjusted(0xFCFCFC) == nil)
    }

    @Test func siteAndStylesheet() async throws {
        let source = try #require(MeetingBrandSource.summary(summary("会议官网：https://exampleconf.org/")))
        let rgb = await source.resolve { url in
            #expect(url.host == "exampleconf.org")
            if url.path == "/" {
                return Data("""
                <script>const ignore='<meta name="theme-color" content="#123456">'</script>
                <meta name=theme-color content="#ffffff">
                <link rel="stylesheet" href="https://other.org/main.css">
                <link href="/style.css" rel="stylesheet">
                """.utf8)
            }
            #expect(url.path == "/style.css")
            return Data(":root { --brand-color: #8DC63F; }".utf8)
        }
        #expect(rgb == 0x588021)
        #expect(await source.resolve { _ in throw URLError(.timedOut) } == nil)
        let icon = await source.resolve { url in
            Data((url.path == "/" ? "<link rel='icon' href='/logo.svg'>" :
                "<svg><path fill='#fff'/><path fill='#68448B'/></svg>").utf8)
        }
        #expect(icon == 0x915CC4)
    }

    @Test func libraryCache() async throws {
        let root = try WorkflowTests().root(), other = try WorkflowTests().root()
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: other) }
        let defaults = try #require(UserDefaults(suiteName: testSuite(UUID().uuidString)))
        let note = summary("会议官网：https://exampleconf.org/")
        let library = LocalLibrary(location: try LibraryLocation(root), articles: [note], skipped: 0)
        let catalog = ShelfCatalog()
        catalog.configure(library, defaults: defaults)
        let link = try #require(catalog.summarySites[note.seriesName])
        let task = catalog.registerMeetingBrand(link, for: note.seriesName) { _ in
            Data("<meta content='#FF6600' name='theme-color'>".utf8)
        }
        await task?.value
        #expect(catalog.meetingColors[note.seriesName] == 0xBD5713)
        let restored = ShelfCatalog()
        restored.configure(library, defaults: defaults)
        #expect(restored.meetingColors[note.seriesName] == 0xBD5713)
        #expect(restored.registerMeetingBrand(link, for: "OCP Global Summit") == nil)
        #expect(restored.registerMeetingBrand(link, for: note.seriesName) == nil)
        restored.configure(LocalLibrary(location: try LibraryLocation(other), articles: [], skipped: 0), defaults: defaults)
        #expect(restored.meetingColors.isEmpty && restored.summarySites.isEmpty)
    }
}
