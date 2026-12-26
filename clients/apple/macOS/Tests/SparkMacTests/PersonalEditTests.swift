import SparkCore
import SparkMobile
import Testing
import Foundation
@testable import SparkMac

struct PersonalEditTests {
    private let file = "---\ntitle: \"甲\"\ntags: [\"一\"]\n---\n\n# 甲\n\n==电网==[^note-1]和==电网==，还有==水==。\n\n[阅读原文](https://example.com)\n\n## 读后感\n\n很好。\n\n[^note-1]: 批注\n"
    private func key(_ words: String, _ order: Int) -> String { MacShare.State.inline + SparkTransport.fingerprint(Data(words.utf8)).prefix(16) + ":\(order)" }
    private func text(_ file: String?) -> PhoneText? { file.map { PhoneText($0.components(separatedBy: "\n---\n\n").last ?? $0, title: "甲", link: "https://example.com") { _ in nil } } }

    @Test func tagsStandInTheHead() {
        #expect(PersonalEdit.tags(file, adding: ["二"], removing: ["一"]) == file.replacing("[\"一\"]", with: "[\"二\"]"))
        #expect(PersonalEdit.tags("正文", adding: ["二"], removing: []) == "---\ntags: [\"二\"]\n---\n\n正文")
        #expect(PersonalEdit.tags("---\ntags: 一, 二\n---\n", adding: ["三"], removing: []) == nil)
    }

    @Test func thoughtsAreReadBackAsTheyWereWritten() {
        #expect(text(PersonalEdit.reflection(file, from: "很好。", to: "很好。\n\n再想想。"))?.reflections == ["很好。\n\n再想想。"])
        #expect(text(PersonalEdit.reflection(file, from: "备注\n\n很好。", to: "备注\n\n不好。"))?.reflections == ["不好。"])
        // The remark stands somewhere else in the file.
        #expect(PersonalEdit.reflection(file, from: "备注\n\n很好。", to: "别的\n\n很好。") == nil)
        #expect(PersonalEdit.reflection(file, from: "很好。", to: "## 标题") == nil)
        let without = PersonalEdit.reflection(file, from: "很好。", to: "")
        #expect(without?.contains("读后感") == false && text(without)?.notes == ["批注", "", ""])
        #expect(text(without.flatMap { PersonalEdit.reflection($0, from: "", to: "新的") })?.reflections == ["新的"])
    }

    @Test func aMarkIsFoundByItsWordsAndOrder() {
        #expect(text(PersonalEdit.mark(file, key: key("电网", 0), note: "改了\n两行"))?.notes == ["改了 两行", "", ""])
        #expect(text(PersonalEdit.mark(file, key: key("电网", 1), note: "第二处"))?.notes == ["批注", "第二处", ""])
        let gone = PersonalEdit.mark(file, key: key("电网", 0), note: nil)
        #expect(text(gone)?.notes == ["", ""] && gone?.contains("note-1") == false && gone?.contains("电网和==电网==") == true)
        #expect(PersonalEdit.mark(file, key: key("没有", 0), note: "") == nil)
    }
}
