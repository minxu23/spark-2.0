import Foundation
import SparkCore

struct ReviewExtract: Sendable, Codable {
    var part = 0
    let text: String
    var comment = ""
    var label = "划线"
    var target: String?
    var occurrence = 0
    var count = 1

    private static let marks = try! NSRegularExpression(pattern: #"(?<!=)==([^= \t\n](?:(?:=?[^=\n])*=?[^= \t\n])?)==(?!=)((?:\[\^note-\d+\])*)"#)
    private static let definition = try! NSRegularExpression(pattern: #"(?m)^\[\^note-(\d+)\]:[ \t]?(.*)$"#)
    private static let reference = try! NSRegularExpression(pattern: #"\[\^note-(\d+)\]"#)
    private static func has(_ mark: StaticString, in source: String) -> Bool {
        var source = source
        return source.withUTF8 { text in
            guard let start = text.baseAddress else { return false }
            return memmem(start, text.count, mark.utf8Start, mark.utf8CodeUnitCount) != nil
        }
    }

    static func parse(_ source: String) -> [Self] {
        // Most articles have neither. Asked byte by byte, this costs next to nothing.
        guard has("==", in: source) || has("## 读后感", in: source) else { return [] }
        let plain = source.replacingOccurrences(
            of:#"(?m)^ {0,3}(`{3,}|~{3,})[^\n]*\n[\s\S]*?^ {0,3}\1[ \t]*$|(`+)[^\n]*?\2|<!--[\s\S]*?-->"#,
            with:"",options:.regularExpression)
        let text = plain as NSString
        let full = NSRange(location:0,length:text.length)
        var definitions: [String:String] = [:]
        for item in definition.matches(in:plain,range:full) {
            definitions[text.substring(with:item.range(at:1))] = text.substring(with:item.range(at:2))
        }
        var extracts: [Self] = []
        var seen: [String:Int] = [:]
        for match in marks.matches(in:AddressSigns.hidden(plain),range:full) {
            let quote = text.substring(with:match.range(at:1))
            let comments = reference.matches(in:plain,range:match.range(at:2)).compactMap {
                definitions[text.substring(with:$0.range(at:1))]
            }
            extracts.append(.init(text:quote,comment:comments.joined(separator:"\n"),
                                  label:comments.isEmpty ? "划线":"批注",occurrence:seen[quote,default:0]))
            seen[quote,default:0] += 1
        }
        for i in extracts.indices { extracts[i].count = seen[extracts[i].text] ?? 1 }
        let afterLink = plain.components(separatedBy:"\n[阅读原文](").last ?? plain
        let lines = afterLink.components(separatedBy:"\n")
        if let i = lines.lastIndex(where: { $0.trimmingCharacters(in:.whitespaces) == "## 读后感" }) {
            let content = lines.dropFirst(i+1).prefix { !$0.hasPrefix("## ") && !$0.hasPrefix("[^note-") }
                .joined(separator:"\n").trimmingCharacters(in:.whitespacesAndNewlines)
            if !content.isEmpty { extracts.append(.init(text:content,label:"读后感",target:"reflection")) }
        }
        return extracts
    }
}

extension Workspace {
    func extracts(_ item: Article) -> [ReviewExtract] {
        item.excerpts + (journal?.privateExtracts(item) ?? [])
    }
    func cite(_ item: Article, _ extract: ReviewExtract) {
        open(item)
        pendingCitation = extract
    }
}
