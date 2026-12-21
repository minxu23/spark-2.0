import Foundation
import Testing
@testable import SparkMac

@MainActor
struct ReaderFontImportTests {
    @Test func webFontHeaders() {
        var bytes = Data(repeating: 0, count: 64)
        bytes.replaceSubrange(0..<4, with: "wOF2".utf8)
        bytes[5] = 1
        bytes[11] = 64
        bytes[13] = 1
        bytes[19] = 48
        bytes[23] = 8
        #expect(ReaderPreferences.validFontHeader(bytes, format: "woff2"))
        #expect(!ReaderPreferences.validFontHeader(bytes, format: "woff"))
        bytes[16] = 2
        #expect(!ReaderPreferences.validFontHeader(bytes, format: "woff2"))
        bytes[16] = 0
        bytes[11] = 63
        #expect(!ReaderPreferences.validFontHeader(bytes, format: "woff2"))
    }

    @Test func invalidWebFontsLeaveChoicesUnchanged() throws {
        let prefs = ReaderPreferences(defaults: nil)
        let original = prefs.layout
        let count = prefs.faces.count
        for ext in ["woff", "woff2"] {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + ext)
            try Data((ext == "woff" ? "wOFF" : "wOF2").utf8).write(to: url)
            defer { try? FileManager.default.removeItem(at: url) }
            #expect(throws: CocoaError.self) { try prefs.addFont(url) }
        }
        #expect(prefs.layout == original)
        #expect(prefs.faces.count == count)
        #expect(prefs.trialFonts.isEmpty)
    }

    @Test func bundledWebFontForBothRoles() throws {
        let css = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/SparkMac/ReaderAssets/math.css")
        let source = try String(contentsOf: css, encoding: .utf8)
        let start = try #require(source.range(of: "data:font/woff2;base64,")).upperBound
        let data = try #require(Data(base64Encoded: String(source[start...].prefix { $0 != ")" })))
        #expect(ReaderPreferences.validFontHeader(data, format: "woff2"))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".WOFF2")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let prefs = ReaderPreferences(defaults: nil)
        let name = try prefs.addFont(url)
        prefs.setHeading(name)
        prefs.setBody(name)
        #expect(prefs.layout.heading == name)
        #expect(prefs.layout.body == name)
        #expect(prefs.trialFonts[name]?.format == "woff2")
        #expect(prefs.trialFonts[name]?.data == data)
    }
}
