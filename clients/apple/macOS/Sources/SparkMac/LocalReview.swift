import SwiftUI
import AppKit

struct ReviewExtract: Sendable, Codable {
    var part = 0
    let text: String
    var comment = ""
    var label = "划线"
    var target: String?
    var occurrence = 0
    var count = 1

    private static let marks = try! NSRegularExpression(pattern: #"(?<!=)==([^=\n](?:=?[^=\n])*)==(?!=)((?:\[\^note-\d+\])*)"#)
    private static let definition = try! NSRegularExpression(pattern: #"(?m)^\[\^note-(\d+)\]:[ \t]?(.*)$"#)
    private static let reference = try! NSRegularExpression(pattern: #"\[\^note-(\d+)\]"#)
    static func parse(_ source: String) -> [Self] {
        guard source.contains("==") || source.contains("## 读后感") else { return [] }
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
        for match in marks.matches(in:plain,range:full) {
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
        var values = item.excerpts
        for (part,doc) in item.documents.enumerated() {
            for entry in journal?.marks(doc.path) ?? [] {
                values.append(.init(part:part,text:entry.quote,comment:entry.comment,
                                    label:entry.comment.isEmpty ? "本机划线":"本机批注",target:entry.id))
            }
        }
        return values
    }
    func cite(_ item: Article, _ extract: ReviewExtract) {
        open(item)
        pendingCitation = extract
    }
}

struct LocalReview: View {
    let workspace: Workspace
    @Environment(ReaderPreferences.self) private var prefs
    @State private var copied = false
    @State private var expanded=Set<String>()
    var body: some View {
        let items = workspace.selectedMaterials
        let groups = items.map { workspace.extracts($0) }
        let count = groups.reduce(0) { $0 + $1.count }
        let common = Dictionary(grouping:items.flatMap { Set($0.tags) },by: { $0 })
            .filter { $0.value.count > 1 }.sorted { $0.value.count == $1.value.count ? $0.key < $1.key : $0.value.count > $1.value.count }
        VStack(alignment:.leading,spacing:18) {
            if items.isEmpty {
                Text("选择资料，汇总划线、批注和读后感。").foregroundStyle(Theme.muted)
                Button("从书架选择") { workspace.go(.library) }
                if !workspace.recentlyRead.isEmpty {
                    Button("加入最近阅读的资料（最多 7 篇）") { workspace.selection = Set(workspace.recentlyRead.prefix(7)) }
                }
            } else {
                HStack {
                    Text("阅读摘录").font(.title2.bold())
                    Text("\(items.count) 篇 · \(count) 条笔记").foregroundStyle(Theme.muted)
                    Spacer()
                    Button(copied ? "已复制" : "复制 Markdown") {
                        let report = items.indices.map { i in
                            let item = items[i]
                            let notes = groups[i].map { "- 【" + $0.label + "】" + $0.text + ($0.comment.isEmpty ? "" : "\n  " + $0.comment) }
                            return (["## " + item.title, item.source, item.summary] + notes).joined(separator:"\n\n")
                        }.joined(separator:"\n\n")
                        NSPasteboard.general.clearContents()
                        copied = NSPasteboard.general.setString("# 阅读摘录\n\n" + report, forType:.string)
                    }
                }
                if !common.isEmpty {
                    Text("共同主题　" + common.prefix(6).map { "#\($0.key) · \($0.value.count) 篇" }.joined(separator:"　"))
                        .foregroundStyle(Theme.muted)
                }
                ForEach(items.indices,id:\.self) { i in
                    let item = items[i]
                    Divider()
                    HStack {
                        Button(item.title) { workspace.open(item) }.buttonStyle(.plain).font(.headline)
                        Spacer()
                        MaterialButton(workspace:workspace,article:item)
                    }
                    Text(item.summary).foregroundStyle(Theme.muted).lineLimit(2)
                    if !groups[i].isEmpty {
                    DisclosureGroup("查看 \(groups[i].count) 条摘录",isExpanded:Binding(get:{expanded.contains(item.id)},set:{ if $0 {expanded.insert(item.id)} else {expanded.remove(item.id)} })) {
                    ForEach(groups[i].indices,id:\.self) { j in
                        let entry = groups[i][j]
                        Button { workspace.cite(item,entry) } label: {
                            VStack(alignment:.leading,spacing:6) {
                                Text(entry.label + "　↗").font(.caption.weight(.medium)).foregroundStyle(prefs.accent)
                                Text(entry.text).lineLimit(6).lineSpacing(4)
                                if !entry.comment.isEmpty { Text(entry.comment).foregroundStyle(Theme.muted) }
                            }.multilineTextAlignment(.leading).frame(maxWidth:.infinity,alignment:.leading)
                        }.buttonStyle(.plain).help("返回原文").padding(.vertical,8)
                    }
                    }
                    }
                }
                Button("继续选择资料") { workspace.go(.library) }.buttonStyle(.link)
            }
        }.onChange(of:workspace.selection) { copied = false }
    }
}
