import Testing
@testable import SparkMac

struct PersonalPatchTests {
    private let file = "---\ntitle: \"甲\"\n---\n\n# 甲\n\n- 来源：示例\n\n第一段有==重要的==[^note-1]话。\n\n第二段。\n\n第三段。\n\n[^note-1]: 批注\n"
    private let phone = "第一段有重要的话。\n\n第二段。\n\n第三段。"

    @Test func onlyTheChangedLineIsWritten() {
        #expect(PersonalPatch.apply(from: phone, to: phone.replacing("第二段。", with: "第二段改了。"), in: file) == file.replacing("第二段。", with: "第二段改了。"))
        #expect(PersonalPatch.apply(from: phone, to: phone, in: file) == file)
    }

    @Test func aMarkStaysAroundItsWords() {
        #expect(PersonalPatch.apply(from: phone, to: phone.replacing("话。", with: "一句话。"), in: file) == file.replacing("话。", with: "一句话。"))
        // Its words are gone, so nobody can say where it belongs.
        #expect(PersonalPatch.apply(from: phone, to: phone.replacing("重要的", with: "次要的"), in: file) == nil)
    }

    @Test func paragraphsComeAndGo() {
        #expect(PersonalPatch.apply(from: phone, to: phone.replacing("第三段。", with: "新的一段。\n\n第三段。"), in: file)?.contains("第二段。\n\n新的一段。\n\n第三段。") == true)
        let shorter = PersonalPatch.apply(from: phone, to: phone.replacing("第二段。\n\n", with: ""), in: file)
        #expect(shorter?.contains("第二段。") == false && shorter?.contains("[^note-1]: 批注") == true)
    }

    @Test func blanksAroundTheTextDoNotMatter() {
        // The phone's text begins and ends without them, and a translation stands below the first line.
        let file = "---\ntitle: \"甲\"\n---\n\n  Insider Brief  \n\nSecond.\n\nLast.  \n"
        #expect(PersonalPatch.apply(from: "Insider Brief  \n\nSecond.\n\nLast.", to: "Insider Brief  \n\n> 内部简报\n\nSecond.\n\n> 第二。\n\nLast.\n\n> 最后。", in: file)
            == "---\ntitle: \"甲\"\n---\n\n  Insider Brief  \n\n> 内部简报\n\nSecond.\n\n> 第二。\n\nLast.  \n\n> 最后。\n")
    }

    @Test func whatTheFileDoesNotHaveIsNotGuessed() {
        #expect(PersonalPatch.apply(from: "原网页：甲\n\n" + phone, to: "原网页：乙\n\n" + phone, in: file) == nil)
    }
}
