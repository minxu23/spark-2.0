import Foundation
import Testing
@testable import SparkMobile

@Suite struct ToneTests {
    /// Which rows of the document each colour stands in, in the light and in the dark.
    private static let names: [(row: String, tones: [Tone])] = [
        ("底色", [.paper]), ("按钮、选中项、搜索框", [.side]), ("卡片、底栏、悬浮按钮", [.soft, .bar]), ("卡片", [.soft]), ("底栏、悬浮按钮", [.bar]), ("弹窗", [.sheet]),
        ("正文", [.ink]), ("次要文字", [.muted]), ("分隔线", [.rule]), ("主色，能点的字", [.accent]), ("进度、开关打开", [.signal]), ("开关关闭", [.off]),
        ("划线底色", [.mark]), ("有批注的划线", [.noted]), ("搜索命中", [.hit]), ("反驳、离线", [.warm]), ("左右滑的操作", [.swipe]), ("分段选中", [.segment])
    ]

    @Test(arguments: [false, true]) func everyColourIsTheOneOfTheDocument(dark: Bool) throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../../..").standardizedFileURL
        let text = try String(contentsOf: root.appending(path: "docs/产品规格/手机版新界面.md"), encoding: .utf8)
        let part = try #require(text.components(separatedBy: dark ? "**深色数值：**" : "**浅色数值：**").dropFirst().first)
        let rows = part.split(separator: "\n").drop { !$0.hasPrefix("|") }.prefix { $0.hasPrefix("|") }
            .map { $0.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) } }
        #expect(rows.first == ["用途"] + Palette.allCases.map(\.title))
        var seen = Set<Tone>()
        for row in rows.dropFirst(2) {
            let tones = try #require(Self.names.first { $0.row == row[0] }?.tones, "\(row[0])")
            for tone in tones {
                #expect(seen.insert(tone).inserted)
                #expect(Palette.allCases.map { String(format: "#%06x", tone.hex($0, dark: dark)) } == Array(row.dropFirst()), "\(row[0])")
            }
        }
        #expect(seen == Set(Tone.allCases))
    }

    /// Cards and buttons must stand out from a sheet, which has nearly the colour of a card.
    @Test func nothingOnASheetHasItsColour() {
        for palette in Palette.allCases {
            let all = [Tone.paper, .soft, .side].map { $0.raised.hex(palette, dark: true) }
            #expect(Set(all).count == 3)
        }
    }

    @Test func theShareSheetLearnsTheChoice() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "spark-look-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let folder = InboxFolder(root.appending(path: "Inbox"))
        #expect(folder.look == (.cloud, .system))
        folder.look = (.ocean, .dark)
        #expect(InboxFolder(folder.root).look == (.ocean, .dark))
        try "nonsense".write(to: root.appending(path: "look"), atomically: true, encoding: .utf8)
        #expect(folder.look == (.cloud, .system))
    }
}

@Suite struct ModelNameTests {
    @Test func aRowNamesTheModelWithoutMakerAndDate() {
        #expect(ModelChoice.short("anthropic/claude-sonnet-5.5") == "claude-sonnet-5.5")
        #expect(ModelChoice.short("claude-haiku-4-5-20251001") == "claude-haiku-4-5")
        #expect(ModelChoice.short("deepseek/deepseek-r1-0528") == "deepseek-r1")
        #expect(ModelChoice.short("maker/model-2025-04-14") == "model")
        #expect(ModelChoice.short("moonshotai/kimi-k2.6") == "kimi-k2.6")
        #expect(ModelChoice.short("maker/model-4096") == "model-4096")
    }
}
