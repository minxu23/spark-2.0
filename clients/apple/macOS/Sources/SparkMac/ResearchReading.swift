import SwiftUI
import SparkCore

struct ResearchPages {
    let title: String
    let order: [String]
    let pages: [String:String]
    let sources: [String:String]
    init(report:String,notebook:String?) {
        let lines = report.components(separatedBy:"\n")
        title = lines.first.map { $0.hasPrefix("# ") ? String($0.dropFirst(2)) : "研究报告" } ?? "研究报告"
        var sections = [String:[String]]()
        var section = "资料"
        let draft = report.contains("研究草稿 · 未通过")
        for line in lines.dropFirst() {
            if ["## 摘要","## 洞见","## 全文"].contains(line) {
                section = String(line.dropFirst(3))
                continue
            }
            // Limits belong with the text they qualify, not with the index.
            if line.hasPrefix("## ") { section = ["## 局限","## 来源说明","## 待核（假设）"].contains(line) ? "全文" : "资料" }
            sections[section,default:[]].append(line)
        }
        if let notebook { sections["底稿"] = [notebook] }
        var result = sections.mapValues { $0.joined(separator:"\n").trimmingCharacters(in:.whitespacesAndNewlines) }
        if draft || result["全文"] == nil {
            result = [draft ? "待核实草稿" : "报告":report]
            if let notebook { result["底稿"] = notebook }
        } else if let status = lines.first(where:{ $0.hasPrefix("> 本期未核定") || $0.hasPrefix("> 部分签发") }) {
            for name in ["摘要","洞见","全文"] {
                if let body = result[name] { result[name] = String(status)+"\n\n"+body }
            }
        }
        pages = result
        order = ["待核实草稿","报告","摘要","洞见","全文","资料","底稿"].filter { result[$0]?.isEmpty == false }
        var citations = [String:String]()
        let raw = (notebook ?? report).components(separatedBy:"## 原文依据").last ?? report
        var active: String?
        for line in raw.split(separator:"\n") {
            if line.hasPrefix("## ") { active = nil }
            if let match = line.prefixMatch(of:/^\[E([0-9]+)\] 资料/) {
                active = String(match.1)
                citations[String(match.1)] = String(line)
            } else if let key = active {
                citations[key,default:""] += "\n"+line
            }
        }
        sources = citations
    }
}

struct ResearchReading: View {
    let document: ResearchPages
    let versions: ResearchVersions?
    let collect: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var page: String

    init(report:String,notebook:String?,versions:ResearchVersions? = nil,collect:(() -> Void)? = nil) {
        let parsed = ResearchPages(report:report,notebook:notebook)
        document = parsed
        self.collect = collect
        self.versions = versions
        _page = State(initialValue:parsed.order.first ?? "报告")
    }

    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            HStack {
                VStack(alignment:.leading) {
                    if let version = versions?.current { Text(version.label).font(.caption).foregroundStyle(.secondary) }
                    Text(document.title).font(.title2.bold()).lineLimit(2)
                }
                Spacer()
                if let collect { Button("收录到资料库") { dismiss(); collect() } }
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            Picker("阅读",selection:$page) {
                ForEach(document.order,id:\.self) { Text($0).tag($0) }
                if versions?.firstDraft != nil { Text("结论变化").tag("结论变化") }
            }.pickerStyle(.segmented).labelsHidden()
            ScrollView {
                let blocks = (document.pages[page] ?? "").components(separatedBy:"\n\n")
                LazyVStack(alignment:.leading,spacing:16) {
                    if page == "结论变化", let versions {
                        ResearchChangeList(changes:versions.changes, sources:[:], excerpts:document.sources)
                        if let draft = versions.firstDraft {
                            DisclosureGroup("研究初稿") { Text(verbatim:draft.markdown) }
                        }
                    } else {
                        ForEach(blocks.indices,id:\.self) { i in block(blocks[i]) }
                    }
                }.padding(12).textSelection(.enabled)
            }.id(page)
        }.padding(24).frame(minWidth:620,idealWidth:760,minHeight:500,idealHeight:640)
    }

    @ViewBuilder private func block(_ text:String) -> some View {
        let refs = text.matches(of:/\[E([0-9]+)\]/).compactMap { document.sources[String($0.1)] }
        if text == "# " + document.title {
            // It stands above the text already.
            EmptyView()
        } else if text == "---" {
            Divider()
        } else if text.hasPrefix("### ") || text.hasPrefix("## ") {
            Text(verbatim:String(text.drop(while: { $0 == "#" || $0 == " " }))).font(.title3.bold()).padding(.top,6)
        } else if text.hasPrefix("|") {
            ScrollView(.horizontal) {
                Grid(alignment:.leading,horizontalSpacing:16,verticalSpacing:10) {
                    let rows = text.components(separatedBy:"\n")
                    ForEach(rows.indices,id:\.self) { i in
                        if i == 1 && rows[i].contains("---") { Divider() }
                        else {
                            GridRow {
                                let cells = rows[i].split(separator:"|",omittingEmptySubsequences:false)
                                ForEach(cells.indices,id:\.self) { k in
                                    Text(verbatim:cells[k].trimmingCharacters(in:.whitespaces)).fontWeight(i == 0 ? .semibold : .regular)
                                }
                            }
                        }
                    }
                }.padding(8)
            }
        } else {
            Text(verbatim:text).font(.system(size:16)).lineSpacing(6)
        }
        if !refs.isEmpty && ["摘要","洞见","全文"].contains(page) {
            DisclosureGroup("核对原文 · \(refs.count) 段") {
                ForEach(refs.indices,id:\.self) { i in Text(verbatim:refs[i]).padding(.vertical,4) }
            }.font(.callout).foregroundStyle(.secondary)
        }
    }
}
