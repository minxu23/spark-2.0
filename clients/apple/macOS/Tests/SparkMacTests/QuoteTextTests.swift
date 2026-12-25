import SparkMobile
import SwiftUI
import Testing
@testable import SparkMac

@Suite struct QuoteTextTests {
    @Test func dropsMarkdownSignsAndKeepsListsAndHeadings() {
        let blocks = QuoteMarkup.blocks("### 结论\n**组合优化**（如[芯片布局](https://example.com/a)）很难。[^note-1]\n\n- 更快==搜索==\n2. 联合优化")
        #expect(blocks.map(\.kind) == [.heading, .paragraph, .item("•"), .item("2.")])
        let words = blocks.map { String(QuoteMarkup.inline($0.text).characters) }
        #expect(words == ["结论", "组合优化（如芯片布局）很难。", "更快搜索", "联合优化"])
        #expect(QuoteMarkup.inline(blocks[1].text).runs.allSatisfy { $0.link == nil })
    }

    @Test func foldsOnlyLongQuotes() {
        #expect(QuoteMarkup.folded(QuoteMarkup.blocks(String(repeating: "字", count: 280))).cut == false)
        let long = QuoteMarkup.folded(QuoteMarkup.blocks("**" + String(repeating: "字", count: 400) + "**"))
        #expect(long.cut)
        #expect(String(QuoteMarkup.inline(long.blocks[0].text).characters) == String(repeating: "字", count: 238) + "…")
        #expect(QuoteMarkup.folded(QuoteMarkup.blocks(Array(repeating: "- 项", count: 9).joined(separator: "\n"))).blocks.count == 6)
    }

    /// With the language of the app, SwiftUI added half a character after each sign of a Chinese face.
    @MainActor @Test func signsInAQuoteTakeOneCharacter() {
        let prefs = ReaderPreferences(defaults: nil)
        #expect(prefs.layout.body == "LXGWWenKai-Regular")
        func width(_ text: String) -> CGFloat {
            NSHostingView(rootView: QuoteWords(blocks: QuoteMarkup.blocks(text), size: 100).environment(prefs).fixedSize()
                .typesettingLanguage(.init(languageCode: .chinese, script: .hanSimplified))).fittingSize.width
        }
        #expect(abs(width("两年，机房") - width("两年的机房")) < 1)
        #expect(abs(width("**两年**，机房") - width("**两年**的机房")) < 1)
    }

    @MainActor @Test func boldChangesFaceOnlyWhereTheTextFaceHasNone() {
        #expect(ReaderPreferences.hasNoBold("LXGWWenKai-Regular"))
        #expect(!ReaderPreferences.hasNoBold("PingFangSC-Regular"))
        #expect(!ReaderPreferences.hasNoBold("system"))
    }

    @MainActor @Test func boldWordsKeepTheLinesApartAsBefore() throws {
        let prefs = ReaderPreferences(defaults: nil), plain = "合成的字，用来看行距。再接一句，凑够三行的长度。"
        func quote(_ text: String) -> CGFloat {
            NSHostingView(rootView: QuoteWords(blocks: QuoteMarkup.blocks(text)).environment(prefs)
                .fixedSize(horizontal: false, vertical: true).frame(width: 190)).fittingSize.height
        }
        if #available(macOS 26, *) { #expect(quote("**合成**" + plain.dropFirst(2)) == quote(plain)) }

        func marked(_ text: String) -> NSAttributedString {
            MarkedDrawing(source: text, role: .body, quoted: false, face: prefs.layout.body, size: 17, line: 1.88,
                          palette: .cloud, marks: []).draw().text
        }
        func height(_ text: NSAttributedString) -> CGFloat {
            text.boundingRect(with: CGSize(width: 208, height: 9999), options: .usesLineFragmentOrigin).height
        }
        let bold = marked("**合成**" + plain.dropFirst(2))
        #expect(bold.attribute(.font, at: 0, effectiveRange: nil) as? NSFont == .systemFont(ofSize: 17, weight: .semibold))
        #expect(abs(height(bold) - height(marked(plain))) < 0.5)
    }
}
