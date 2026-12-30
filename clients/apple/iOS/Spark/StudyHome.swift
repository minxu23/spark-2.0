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
    @Environment(\.dynamicTypeSize) private var typeSize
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
                Text(verbatim: summary).font(.callout).lineSpacing(8).lineLimit(typeSize.isAccessibilitySize ? nil : 3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .foregroundStyle(Color.tone(.muted))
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
            StudyReadingMaterials(target: .report(report))
        }
        ForEach(catalog.drafts.prefix(all ? catalog.drafts.count : 2)) { draft in
            StudyLine(label: t("本机草稿", "Local draft"), tone: .signal, title: draft.dialogue.question,
                      detail: t.step(draft.dialogue.step) + " · " + draft.created.formatted(date: .abbreviated, time: .shortened)) {
                open(StudyDesk(draft: draft.dialogue))
            }
            StudyReadingMaterials(target: .draft(draft))
        }
        if catalog.drafts.count > 2 || catalog.reports.count > 2 {
            Button(all ? t("收起", "Show less") : t("全部主题与草稿", "All topics and drafts")) { all.toggle() }.buttonStyle(RoomyButton())
        }
    }
}

/// The chrome owns scrolling, margins and the switch back to the shelf.
struct StudyPanel: View {
    let connection: Connection
    @Environment(Place.self) private var place
    @Environment(MobileSession.self) private var session
    @Environment(SparkChrome.self) private var chrome
    @Environment(\.scenePhase) private var phase
    @StudyLanguage private var t
    @Environment(StudyCatalog.self) private var catalog

    private var active: StudyDesk? {
        if case .study(var desk) = place.review {
            while let child = desk.child { desk = child }
            return desk
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if session.current === connection, phase == .active {
                if connection.isLocal, session.episodes != nil {
                    localPanel.disabled(active?.busy == true || active?.readingSource == true)
                } else {
                    history
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(Color.tone(.ink)).tint(Color.tone(.accent))
    }

    @ViewBuilder private var localPanel: some View {
        let report = active == nil ? catalog.featured : active?.archive
        let draft = active == nil ? catalog.drafts.first?.dialogue : active?.frame
        StudyHeading(text: t("当前主题", "Current topic"))
        if let report {
            StudyLine(label: t("研究主题", "Research topic"), title: report.studyTitle,
                      detail: t.status(report.versions?.current?.status), compact: true) { show(.overview) }
        } else if active?.archiveID != nil {
            FormWords(t("档案尚未通过核对。", "Archive not verified."))
        } else if let draft {
            StudyLine(label: t.step(draft.step), title: draft.question.isEmpty ? t("新建研究主题", "New topic") : draft.question,
                      compact: true) { show(.research) }
        } else if catalog.loading {
            ProgressView()
        } else {
            Button(t("新建研究主题", "New topic")) { show(.research) }.buttonStyle(RoomyButton())
        }
        StudyHeading(text: t("研究档案", "Archives")).padding(.top, 15)
        if active?.archiveID == nil || report != nil {
            Button { show(.materials) } label: {
                StudyShortcut(title: t("研究材料", "Materials"), value: String(report?.excerpts?.count ?? active?.selectedCount ?? 0))
            }
            if let report { StudyReadingMaterials(target: .report(report)) }
            else if let draft, let saved = catalog.drafts.first(where: { $0.dialogue == draft }) {
                StudyReadingMaterials(target: .draft(saved))
            }
        }
        if let run = session.episodes?.study, active?.studyID == run.id, run.archiveID == nil {
            StudyHeading(text:t("研究进程", "Research progress")).padding(.top,15)
            Button { show(.report) } label: {
                StudyShortcut(title:run.stream?.draft == nil ? t("已写章节", "Chapters") : t("研究初稿", "Draft"),
                              value:run.running ? t("进行中", "In progress") : t("已暂停", "Paused"))
            }
            if let stream = run.stream, !stream.changes.isEmpty {
                Button { active?.showingChanges = true; show(.report) } label: {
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
                Button { show(.overview, detail: .judgments) } label: {
                    StudyShortcut(title: t("判断记录", "Claim history"))
                }
                Button { show(.overview, detail: .decisions) } label: {
                    StudyShortcut(title: t("复核判断", "Review claims"), value: String(report.pendingClaims(after: active?.decisions ?? []).count))
                }
            }
        }
        StudyHeading(text: t("跟踪", "Following")).padding(.top, 15)
        Button(t("管理关注", "Manage following")) {
            if chrome.form != .pad { chrome.closePanel() }
            chrome.sheet = .following
        }.buttonStyle(RoomyButton())
        if active == nil {
            Button(t("向 Spark 提问", "Ask Spark")) { navigate(.discussion) }.buttonStyle(RoomyButton())
            history
        }
    }

    @ViewBuilder private var history: some View {
        if connection.hasReviews, connection.sessions.problem == nil, let entries = connection.sessions.value, !entries.isEmpty {
            StudyHeading(text: t("最近讨论", "Recent discussions"))
            ForEach(entries.prefix(3)) { item in
                if let id = item.target.id {
                    StudyLine(label: "", title: item.title, compact: true) { navigate(.session(id)) }
                }
            }
        }
        if connection.hasFilters, connection.reports.problem == nil, !connection.reports.items.isEmpty {
            StudyHeading(text: t("复盘报告", "Review reports"))
            ForEach(connection.reports.items.prefix(4), id: \.key) { item in
                StudyLine(label: "", title: item.title, compact: true) { navigate(.report(item.key)) }
            }
        } else if !connection.isLocal, connection.sessions.value?.isEmpty ?? true {
            FormWords(t("暂无可打开的记录。", "No records available."))
        }
    }

    private func show(_ section: StudyDesk.Section, detail: StudyDesk.Detail? = nil) {
        if let active {
            if detail == .decisions { active.openReview() }
            else if detail == .judgments { active.openReview(.history) }
            else if let detail { active.detail = detail }
            else { active.show(section) }
            if chrome.form != .pad { chrome.closePanel() }
        } else {
            let desk = StudyDesk(draft: catalog.featured == nil ? catalog.drafts.first?.dialogue ?? .init() : .init(),
                                 archive: catalog.featured?.id, section: section, detail: detail)
            navigate(.study(desk))
        }
    }

    private func navigate(_ choice: ReviewChoice) {
        guard session.current === connection else { return }
        place.review = choice
        if chrome.form != .pad { chrome.closePanel() }
    }
}

struct StudyStart: View {
    let start: (String) -> Void
    @StudyLanguage private var t
    @Environment(\.dismiss) private var dismiss
    @State private var question = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    StudyTitle(text: t("新建研究主题", "New research topic"))
                    Spacer()
                    Button(t("关闭", "Close")) { dismiss() }
                }
                FormWords(t("写下一个可以用证据检验的问题。", "Write a question you can test against evidence."))
                StudyField(title: t("研究问题", "Research question"), value: $question, lines: 3)
                let value = question.trimmingCharacters(in: .whitespacesAndNewlines)
                Button(t("开始研究", "Start research")) { start(value) }
                    .buttonStyle(StudyAction()).disabled(value.isEmpty)
            }.padding(22)
        }.presentationDetents([.medium, .large])
    }
}

/// Share the window's actual following preferences with Today. The preview
/// shows only the plan and known due dates, never a prediction of new evidence.
struct StudyTracking: View {
    let archive: ResearchArchive
    let decisions: [StudyDecision]
    var showPreview = false
    @Environment(SparkChrome.self) private var chrome
    @Environment(MobileSession.self) private var session
    @Environment(\.scenePhase) private var phase
    @StudyLanguage private var t
    @State private var settings = false
    @State private var preview = false

    var body: some View {
        let morning = MorningDesk.inWindow(chrome)
        let paused = morning.preferences.paused.contains(archive.id)
        VStack(alignment: .leading, spacing: 12) {
            if showPreview {
                StudyRule()
                StudyHeading(text: t("下一次跟踪", "Next check"))
                Text(verbatim: paused ? t("跟踪已暂停。按日期安排的复核仍然保留。", "Tracking paused. Scheduled reviews remain.") :
                    t("本机按当前判断核对新资料。检查计划为", "Review new sources against the current claim. Plan: ") + morning.plan)
                    .font(.callout).lineSpacing(7).foregroundStyle(Color.tone(.muted))
            }
            StudyActions {
                Button(paused ? t("恢复跟踪", "Resume tracking") : t("暂停跟踪", "Pause tracking")) {
                    if paused { morning.preferences.paused.remove(archive.id) } else { morning.preferences.paused.insert(archive.id) }
                }
                Button(t("跟踪设置", "Tracking settings")) { settings = true }
            }.buttonStyle(RoomyButton())
            if showPreview {
                Button(preview ? t("收起预览", "Hide preview") : t("预览翌日简报", "Preview tomorrow")) {
                    preview.toggle()
                }.buttonStyle(StudyAction())
                if preview, let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: .now) {
                    let latest = Dictionary(grouping: decisions, by: \.claim).values.compactMap { $0.last }
                    let count = latest.filter { item in
                        guard let due = item.due else { return false }
                        return Calendar.current.compare(due, to: tomorrow, toGranularity: .day) != .orderedDescending
                    }.count
                    StudyQuote(label: tomorrow.formatted(date: .abbreviated, time: .omitted),
                               text: t("截至明天有 \(count) 项到期复核。新资料须在检查后确认。", "\(count) reviews due by tomorrow. New sources have yet to be checked."))
                }
            }
        }
        .sheet(isPresented: $settings) {
            if phase == .active, let connection = session.current, connection.isLocal {
                NavigationStack {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            MorningTracking(connection: connection, route: .settings, desk: morning, report: archive)
                        }.padding(22)
                    }
                    .navigationTitle(t("跟踪设置", "Tracking settings")).navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(t("完成", "Done")) { settings = false }
                        }
                    }
                }
            }
        }
    }
}
