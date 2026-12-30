import SparkCore
import SparkMobile
import SwiftUI

extension View {
    func studyRow(_ margin: CGFloat) -> some View {
        listRowInsets(EdgeInsets(top: 0, leading: margin, bottom: 0, trailing: margin))
            .listRowSeparator(.hidden).listRowBackground(Color.tone(.paper))
    }
}

struct StudyLead<Actions: View>: View {
    let label: String
    let title: String
    let summary: String
    var pending = false
    @ViewBuilder let actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            StudyLabel(text: label, tone: pending ? .warm : .accent)
            StudyTitle(text: title)
            if !summary.isEmpty {
                Text(verbatim: summary).font(.callout).lineSpacing(8).lineLimit(3).foregroundStyle(Color.tone(.muted))
            }
            StudyActions { actions }
            StudyRule()
        }.padding(.top, 22)
    }
}

struct StudyShortcut: View {
    let title: String
    var icon: String? = nil
    var value = ""
    var expanded = false

    var body: some View {
        HStack(spacing: 10) {
            if let icon { Image(systemName: icon).foregroundStyle(Color.tone(.muted)).accessibilityHidden(true) }
            Text(verbatim: title).foregroundStyle(Color.tone(.ink))
            Spacer(minLength: 0)
            Text(verbatim: value).font(.meta).foregroundStyle(Color.tone(.muted))
            Image(systemName: expanded ? "chevron.down" : "chevron.right")
                .font(.caption).foregroundStyle(Color.tone(.muted)).accessibilityHidden(true)
        }.font(.callout).frame(minHeight: 51).contentShape(.rect)
    }
}

struct StudyTopics: View {
    let catalog: StudyCatalog
    @Binding var all: Bool
    let open: (StudyDesk) -> Void
    @StudyLanguage private var t

    var body: some View {
        ForEach(catalog.reports.prefix(all ? catalog.reports.count : 2)) { report in
            StudyLine(label: t("研究主题", "Research topic"), title: report.studyTitle,
                      detail: t.status(report.versions?.current?.status) + " · " + report.created.formatted(date: .abbreviated, time: .omitted)) {
                open(StudyDesk(archive: report.id, section: .overview))
            }
        }
        ForEach(catalog.drafts.prefix(all ? catalog.drafts.count : 2)) { draft in
            StudyLine(label: t("本机草稿", "Local draft"), tone: .signal, title: draft.dialogue.question,
                      detail: t.step(draft.dialogue.step) + " · " + draft.created.formatted(date: .abbreviated, time: .shortened)) {
                open(StudyDesk(draft: draft.dialogue))
            }
        }
        if catalog.drafts.count > 2 || catalog.reports.count > 2 {
            Button(all ? t("收起", "Show less") : t("全部主题与草稿", "All topics and drafts")) { all.toggle() }.buttonStyle(RoomyButton())
        }
    }
}

/// Local research shortcuts do not replace the service-backed Review pages.
struct StudyPanel: View {
    let episodes: Episodes
    let desk: StudyDesk
    @Environment(MobileSession.self) private var session
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @StudyLanguage private var t

    var body: some View {
        ScrollView {
            if session.episodes === episodes, session.current?.isLocal == true, phase == .active {
                VStack(alignment: .leading, spacing: 8) {
                    localPanel
                }
                .disabled(desk.busy || desk.readingSource)
                .padding(22)
            }
        }
        .foregroundStyle(Color.tone(.ink)).tint(Color.tone(.accent))
        .presentationDetents([.medium, .large])
    }

    @ViewBuilder private var localPanel: some View {
        let report = desk.archive
        let draft = desk.frame
        StudyHeading(text: t("当前主题", "Current topic"))
        if let report {
            StudyLine(label: t("研究主题", "Research topic"), title: report.studyTitle,
                      detail: t.status(report.versions?.current?.status), compact: true) { show(.overview) }
        } else if desk.archiveID != nil {
            FormWords(t("档案尚未通过核对。", "Archive not verified."))
        } else {
            StudyLine(label: t.step(draft.step), title: draft.question.isEmpty ? t("新建研究主题", "New topic") : draft.question,
                      compact: true) { show(.research) }
        }
        StudyHeading(text: t("研究档案", "Archives")).padding(.top, 15)
        if desk.archiveID == nil || report != nil {
            Button { show(.materials) } label: {
                StudyShortcut(title: t("研究材料", "Materials"), value: String(report?.excerpts?.count ?? desk.selectedCount))
            }
        }
        if let run = session.episodes?.study, desk.studyID == run.id, run.archiveID == nil {
            StudyHeading(text:t("研究进程", "Research progress")).padding(.top,15)
            Button { show(.report) } label: {
                StudyShortcut(title:run.stream?.draft == nil ? t("已写章节", "Chapters") : t("研究初稿", "Draft"),
                              value:run.running ? t("进行中", "In progress") : t("已暂停", "Paused"))
            }
            if let stream = run.stream, !stream.changes.isEmpty {
                Button { desk.showingChanges = true; show(.report) } label: {
                    StudyShortcut(title:t("结论变化", "Changes"), value:String(stream.changes.count))
                }
            }
        }
        if let report {
            Button { show(.report) } label: {
                StudyShortcut(title: t("研究报告", "Report"), value: t.status(report.versions?.current?.status))
            }
            Button { show(.overview, detail: .history) } label: {
                StudyShortcut(title: t("版本记录", "History"), value: String(report.versions?.versions.count ?? 0))
            }
            if !report.claims.isEmpty {
                Button { show(.overview, detail: .decisions) } label: {
                    StudyShortcut(title: t("复核判断", "Review claims"), value: String(report.studyPending.count))
                }
            }
        }
    }

    private func show(_ section: StudyDesk.Section, detail: StudyDesk.Detail? = nil) {
        guard session.episodes === episodes, session.current?.isLocal == true else { return }
        dismiss()
        if let detail { desk.detail = detail } else { desk.show(section) }
    }
}
