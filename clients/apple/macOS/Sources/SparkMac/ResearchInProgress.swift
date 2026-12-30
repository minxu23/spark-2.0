import SparkCore
import SwiftUI

struct ResearchChangeList: View {
    let changes: [ResearchVersions.Change]
    let sources: [Int:ResearchCorpus.Passage]
    var excerpts: [String:String] = [:]

    var body: some View {
        if changes.isEmpty { Text("暂无结论变化").foregroundStyle(.secondary) }
        ForEach(changes) { item in
            let title = item.evidenceOnly ? "补正引文" : (item.after ?? item.before)?.text ?? item.id
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 10) {
                    if let before = item.before { row("初稿", before) }
                    if let after = item.after { row("修改后", after) }
                    if !item.reason.isEmpty { Text(verbatim:item.reason).foregroundStyle(.secondary) }
                }.padding(.vertical,6)
            } label: {
                Text(verbatim:status(item.outcome)+" · "+title).lineLimit(2)
            }
        }
    }

    private func status(_ value: ResearchVersions.Change.Outcome) -> String {
        switch value {
        case .proposed: "待核"
        case .reviewed: "已复核，待终审"
        case .adopted: "已采纳"
        case .removed: "已撤下"
        case .withheld: "本版未纳入"
        }
    }

    private func row(_ label:String, _ item:ResearchVersions.Item) -> some View {
        VStack(alignment:.leading, spacing:6) {
            Text(verbatim:label+" · "+item.kind).font(.caption.bold())
            Text(verbatim:item.text)
            ForEach(Array(Set(item.evidence)).sorted(),id:\.self) { n in
                if let p = sources[n] { ResearchPassage(passage:p) }
                else if let text = excerpts[String(n)] {
                    DisclosureGroup {
                        Text(verbatim:text).lineSpacing(5).padding(.vertical,6)
                    } label: {
                        Text(verbatim:String(text.prefix(while:{ $0 != "：" }))).foregroundStyle(.secondary)
                    }
                } else { Text("E\(n) · 原段不可用").foregroundStyle(.secondary) }
            }
        }
    }
}

private struct ResearchPassage: View {
    let passage: ResearchCorpus.Passage
    var body: some View {
        DisclosureGroup {
            Text(verbatim:passage.text).lineSpacing(5).padding(.vertical,6)
        } label: {
            Text(verbatim:"E\(passage.id) · \(passage.title) · 第 \(passage.paragraph) 段").foregroundStyle(.secondary)
        }
    }
}

struct ResearchInProgress: View {
    let stream: ResearchStream
    let step: String
    @Environment(\.dismiss) private var dismiss
    @State private var tab = "进展"
    @State private var page = ResearchDialogue.Page.summary

    var body: some View {
        VStack(alignment:.leading,spacing:15) {
            HStack {
                Text(stream.phase == .paused ? "研究已暂停" : stream.draft == nil ? "研究进展" : "研究初稿 · 待核").font(.title2.bold())
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            if stream.phase != .paused { Text(verbatim:step).foregroundStyle(.secondary) }
            if !stream.waiting.isEmpty {
                TimelineView(.periodic(from:.now,by:1)) { tick in
                    ForEach(stream.waiting) { work in
                        let seconds = max(0,Int(tick.date.timeIntervalSince(work.start)))
                        if seconds >= 30 {
                            Text(verbatim:"等待模型 · "+work.stage+" "+work.detail+" · "+String(format:"%d:%02d",seconds/60,seconds%60))
                                .monospacedDigit().font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Picker("阅读",selection:$tab) {
                Text("进展").tag("进展")
                if stream.draft != nil { Text("初稿").tag("初稿") }
                Text("结论变化 · \(stream.changes.count)").tag("变化")
            }.pickerStyle(.segmented).labelsHidden()
            ScrollView {
                LazyVStack(alignment:.leading,spacing:15) {
                    if tab == "变化" {
                        ResearchChangeList(changes:stream.changes,sources:stream.passages)
                    } else if tab == "初稿", let draft = stream.draft {
                        Picker("初稿", selection:$page) {
                            ForEach(ResearchDialogue.Page.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                        }.pickerStyle(.segmented).labelsHidden()
                        Text(verbatim:page.text(in:draft.markdown)).lineSpacing(6)
                        DisclosureGroup("核对初稿引文") { references(draft.items.flatMap(\.evidence)) }
                    } else {
                        let time = stream.milestones
                        if time.resumed { Text("从本机断点恢复").foregroundStyle(.secondary) }
                        else if time.firstNotesMS != nil {
                            HStack {
                                milestone("首份笔记", time.firstNotesMS)
                                milestone("首章可读", time.firstChapterMS)
                                milestone("初稿可读", time.draftMS)
                            }.font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        if let draft = stream.draft {
                            Text("已核查 \(stream.reviewed.count) / \(draft.sections.flatMap(\.items).count) 项正文判断。初稿可先读，终审通过后另存报告。")
                        }
                        if !stream.chapters.isEmpty {
                            Text("章节草稿 · 已写 \(stream.chapters.count) / \(stream.plan.count) 章").font(.headline)
                            ForEach(stream.chapters,id:\.number) { part in
                                Text(verbatim:part.title).font(.title3.bold())
                                ForEach(part.items,id:\.id) { row in
                                    Text(verbatim:"【"+row.kind+"】"+row.text).lineSpacing(6)
                                    references(row.evidence)
                                }
                            }
                        }
                        ForEach(stream.plan.indices,id:\.self) { i in
                            let job = stream.plan[i]
                            DisclosureGroup(job.title) { Text(verbatim:job.task); references(job.evidence) }
                        }
                        if !stream.findings.isEmpty { Text("精读笔记 · 待核").font(.headline); Text(verbatim:stream.findings) }
                        if !stream.counter.isEmpty { Text("独立反证").font(.headline); Text(verbatim:stream.counter) }
                        Text("本轮原段").font(.headline)
                        references(stream.selected.isEmpty ? stream.passages.keys.sorted() : stream.selected)
                    }
                }.frame(maxWidth:.infinity,alignment:.leading).textSelection(.enabled).padding(10)
            }.id(tab)
        }.padding(24).frame(minWidth:650,idealWidth:780,minHeight:500,idealHeight:660)
        .onAppear { if stream.draft != nil { tab = "初稿" } }
    }

    @ViewBuilder private func milestone(_ label:String, _ ms:Int?) -> some View {
        if let ms { Text(verbatim:label+" "+String(format:"%d:%02d", ms/60000, ms/1000%60)) }
    }

    private func references(_ ids:[Int]) -> some View {
        ForEach(Array(Set(ids)).sorted(),id:\.self) { n in
            if let p = stream.passages[n] { ResearchPassage(passage:p) }
        }
    }
}
