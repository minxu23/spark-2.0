import SparkCore
import SparkMobile
import SwiftUI

struct StudyLive: View {
    let episodes: Episodes
    let run: StudyRun
    @Bindable var desk: StudyDesk
    @Binding var limit: Int
    let resume: () -> Void
    @StudyLanguage private var t

    var body: some View {
        VStack(alignment:.leading, spacing:15) {
            if run.running {
                StudyLabel(text:run.stream?.draft == nil ? t("研究进行中", "In progress") : t("研究初稿 · 后台审阅中", "Draft · reviewing"))
                Text(verbatim:run.progress).font(.subheadline).foregroundStyle(Color.tone(.muted))
                FormWords(t("可离开本页。切到其他应用时暂停，回来后可从断点继续。", "You can leave this page. Switching apps pauses the run until you resume it."))
            } else {
                StudyLabel(text:t("已暂停 · 尚未交付", "Paused · not delivered"),tone:.warm)
                if let message = run.failure { Text(verbatim:message) }
                Stepper(t("累计调用上限 \(limit) 次", "Total call limit: \(limit)"), value:$limit, in:8...256, step:8)
                Button(t("核对并继续", "Review and resume"),action:resume).buttonStyle(StudyAction())
            }
            if let stream = run.stream {
                StudyMilestones(timing:stream.milestones)
                switch desk.section {
                case .materials:
                    StudyHeading(text:t("本轮原段", "Source passages"))
                    StudyCitations(ids:stream.passages.keys.sorted(),source:lookup)
                case .overview, .research:
                    Text(verbatim:run.frame.brief).lineSpacing(6)
                    progress(stream)
                    Button(t("阅读已写部分", "Read available sections")) { desk.show(.report) }.buttonStyle(StudyAction())
                case .report:
                    if let draft = stream.draft {
                        let count = draft.sections.flatMap(\.items).count
                        Text(t("正文已核 \(stream.reviewed.count) / \(count) 项", "Checked \(stream.reviewed.count) / \(count) body claims")).font(.subheadline)
                        StudyChanges(changes:stream.changes, expanded:$desk.showingChanges, source:lookup)
                        Picker(t("研究初稿", "Draft"), selection:$desk.reportPage) {
                            Text(t("摘要", "Summary")).tag(ResearchDialogue.Page.summary)
                            Text(t("洞见", "Insights")).tag(ResearchDialogue.Page.insights)
                            Text(t("全文", "Full text")).tag(ResearchDialogue.Page.body)
                        }.pickerStyle(.segmented)
                        if desk.reportPage == .body { chapters(draft.sections) }
                        else {
                            let prefix = desk.reportPage == .summary ? "S" : "I"
                            ForEach(draft.lead.filter { $0.id.hasPrefix(prefix) }, id:\.id) { row in
                                StudyClaim(row:row, source:lookup)
                            }
                        }
                    } else if stream.chapters.isEmpty {
                        progress(stream)
                    } else {
                        StudyHeading(text:t("章节草稿 · 已写 \(stream.chapters.count) / \(stream.plan.count) 章", "Draft · \(stream.chapters.count) / \(stream.plan.count) chapters"))
                        chapters(stream.chapters)
                    }
                }
            }
        }.textSelection(.enabled)
    }

    private func lookup(_ id:Int) -> (String,StudyPassage)? {
        guard let p = run.stream?.passages[id], p.source > 0, p.source <= run.samples.count else { return nil }
        return (p.title, StudyPassage(episodes:episodes, desk:desk, sample:run.samples[p.source-1], text:p.text))
    }

    @ViewBuilder private func progress(_ stream:ResearchStream) -> some View {
        if !stream.plan.isEmpty {
            StudyHeading(text:t("研究提纲", "Outline"))
            ForEach(stream.plan.indices,id:\.self) { n in
                let part = stream.plan[n]
                Text(verbatim:part.title).font(.headline)
                Text(verbatim:part.task).lineSpacing(5)
                StudyCitations(ids:part.evidence, source:lookup)
            }
        }
        if !stream.findings.isEmpty {
            StudyHeading(text:t("精读笔记 · 待核", "Reading notes · unverified"))
            Text(verbatim:stream.findings).lineSpacing(6)
        }
        if !stream.counter.isEmpty {
            StudyHeading(text:t("独立反证", "Counterevidence"))
            Text(verbatim:stream.counter).lineSpacing(6)
        }
        let selected = stream.selected.isEmpty ? stream.passages.keys.sorted() : stream.selected
        StudyHeading(text:t("可查阅的原段 · \(selected.count)", "Available passages · \(selected.count)"))
        StudyCitations(ids:selected, source:lookup)
    }

    private func chapters(_ parts:[ResearchVersions.Section]) -> some View {
        ForEach(parts, id:\.number) { part in
            StudyHeading(text:part.title)
            ForEach(part.items,id:\.id) { row in StudyClaim(row:row, source:lookup) }
        }
    }
}

private struct CheckedPassage: View {
    let passage: StudyPassage
    @State private var verified = false
    @Environment(MobileSession.self) private var session
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Group {
            if verified, phase == .active, session.current?.isLocal == true,
               session.episodes === passage.episodes { passage }
            else { ProgressView() }
        }.task(id:phase) {
            verified = false
            guard phase == .active else { return }
            if let sample = passage.sample {
                let allowed = await passage.episodes.readableSample(sample)
                guard !Task.isCancelled else { return }
                if !allowed { passage.desk.invalidSample = sample.id }
                verified = allowed
            } else if let archive = passage.archive {
                let allowed = await passage.episodes.readableReport(archive)
                guard !Task.isCancelled, passage.desk.archiveID == archive.id else { return }
                if !allowed { passage.desk.archive = nil }
                verified = allowed
            }
        }
    }
}

private struct StudyCitations: View {
    let ids: [Int]
    let source: (Int) -> (String,StudyPassage)?
    @StudyLanguage private var t
    var body: some View {
        ForEach(Array(Set(ids)).sorted(),id:\.self) { n in
            if let (title, passage) = source(n) {
                DisclosureGroup {
                    CheckedPassage(passage:passage).padding(.vertical,8)
                } label: {
                    Text(verbatim:title+" · E\(n)").font(.subheadline).frame(minHeight:42,alignment:.leading)
                }
            } else {
                FormWords(t("E\(n) 原段不可用", "E\(n) unavailable"))
            }
        }
    }
}

private struct StudyClaim: View {
    let row: ResearchVersions.Item
    let source: (Int) -> (String,StudyPassage)?
    var body: some View {
        VStack(alignment:.leading, spacing:7) {
            StudyLabel(text:row.kind)
            Text(verbatim:row.text).lineSpacing(7)
            StudyCitations(ids:row.evidence,source:source)
        }
    }
}

struct StudyChanges: View {
    let changes:[ResearchVersions.Change]
    @Binding var expanded: Bool
    let source:(Int) -> (String,StudyPassage)?
    @StudyLanguage private var t

    var body: some View {
        if !changes.isEmpty {
            DisclosureGroup(isExpanded:$expanded) {
                ForEach(changes) { item in
                    DisclosureGroup {
                        VStack(alignment:.leading, spacing:10) {
                            if let old = item.before {
                                StudyHeading(text:t("初稿", "Draft"))
                                StudyClaim(row:old,source:source)
                            }
                            if let new = item.after {
                                StudyHeading(text:t("修改后", "Revision"))
                                StudyClaim(row:new,source:source)
                            }
                            if !item.reason.isEmpty {
                                StudyHeading(text:t("审阅依据", "Review notes"))
                                Text(verbatim:item.reason).lineSpacing(5)
                            }
                        }.padding(.bottom,12)
                    } label: {
                        VStack(alignment:.leading,spacing:6) {
                            StudyLabel(text:label(item))
                            Text(verbatim:(item.after ?? item.before)?.text ?? item.id).lineLimit(2)
                        }.padding(.vertical,10)
                    }
                }
            } label: {
                StudyHeading(text:t("结论变化 · \(changes.count)", "Changes · \(changes.count)"))
            }
        }
    }

    private func label(_ change: ResearchVersions.Change) -> String {
        let tag = change.evidenceOnly ? t("引文调整 · ", "Citations · ") : ""
        switch change.outcome {
        case .proposed: return tag + t("待核", "Proposed")
        case .reviewed: return tag + t("已复核，待终审", "Checked · pending final review")
        case .adopted: return tag + t("已采纳", "Adopted")
        case .removed: return t("已撤下", "Removed")
        case .withheld: return t("本版未纳入", "Not included")
        }
    }
}

struct StudyMilestones: View {
    let timing: ResearchTrace.Milestones
    @StudyLanguage private var t

    var body: some View {
        if timing.resumed {
            StudyLabel(text:t("从本机断点恢复", "Restored from a local checkpoint"))
        } else if timing.firstNotesMS != nil {
            DisclosureGroup(t("研究进程", "Progress")) {
                row(t("首份笔记", "First notes"),timing.firstNotesMS)
                row(t("首章可读", "First chapter"),timing.firstChapterMS)
                row(t("初稿可读", "Complete draft"),timing.draftMS)
                row(t("审阅结束", "Review finished"),timing.completedMS)
            }
        }
    }

    @ViewBuilder private func row(_ name:String, _ ms:Int?) -> some View {
        if let ms {
            LabeledContent(name,value:String(format:"%d:%02d",ms/60000,ms/1000%60))
                .font(.callout.monospacedDigit()).padding(.vertical,5)
        }
    }
}
