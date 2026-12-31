import Combine
import SparkCore
import SparkMobile
import SwiftUI

private extension Notification.Name {
    static let readingCitationAdded = Notification.Name("Spark.readingCitationAdded")
}

private extension StudyCitationTarget {
    var title: String {
        switch self {
        case .report(let report): report.studyTitle
        case .draft(let draft): draft.dialogue.question
        }
    }

    func detail(_ t: ReadingLabels) -> String {
        let kind: String, date: Date
        switch self {
        case .report(let report): (kind, date) = (t("研究档案", "Archive"), report.created)
        case .draft(let draft): (kind, date) = (t("本机草稿", "Local draft"), draft.created)
        }
        return kind + " · " + date.formatted(date: .abbreviated, time: .shortened) + " · " + String(id.suffix(6))
    }
}

private extension StudyCitation {
    func location(_ t: ReadingLabels) -> String {
        let part = summary ? t("小结", "Summary") : t("正文", "Text")
        return part + " · " + t("第 \(paragraph + 1) 段", "Paragraph \(paragraph + 1)") + " · v\(revision)"
    }
}

struct ReadingCitationPicker: View {
    let page: ReaderPage
    let episodes: Episodes
    let access: Episodes.CitationAccess
    let revision: Int
    let paragraph: Int
    let section: ReadingSection
    let block: Int
    @Environment(\.dismiss) private var dismiss
    @Environment(\.sparkMargin) private var margin
    @ReadingLanguage private var t
    @State private var catalog = StudyCatalog()
    @State private var reference: StudyCitation?
    @State private var selected: StudyCitationTarget?
    @State private var question = ""
    @State private var saved = false
    @State private var failed = false
    @State private var action: Action?
    private enum Action { case add, back }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 15) {
                if failed {
                    Note(text: t("原段或主题已变化、无权引用或暂时不可用。请返回重新查证。",
                                 "The passage or topic changed or is unavailable. Check it again."))
                } else if let reference, episodes.matchesCitation(reference, on: page), let document = page.document,
                          let quote = page.words(of: paragraph, in: section) {
                    StudyQuote(label: "《" + document.title + "》 · " + reference.location(t), text: quote)
                    if saved, let selected {
                        StudyLabel(text: t("已加入研究材料", "Added to research materials"), tone: .signal)
                        Text(verbatim: selected.title).font(.headline)
                        Text(verbatim: selected.detail(t)).font(.footnote).foregroundStyle(Color.tone(.muted))
                        StudyReadingMaterials(target: selected)
                    } else {
                        selection
                    }
                    Button(t("回到原段", "Return to passage")) { action = .back }.buttonStyle(RoomyButton())
                } else if reference != nil {
                    Note(text: t("原段已变化，请重新选择。", "Passage changed. Select it again."))
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: 690, alignment: .leading).padding(margin)
            .disabled(action != nil)
        }
        .foregroundStyle(Color.tone(.ink)).background(Color.tone(.paper))
        .task {
            do {
                let ref = try await current()
                await catalog.load(episodes)
                guard !Task.isCancelled, access == episodes.citationAccess else { return }
                reference = ref
            } catch { if !Task.isCancelled { failed = true } }
        }
        .task(id: action) {
            guard let action, let reference else { return }
            defer { self.action = nil }
            do {
                guard try await current() == reference else { throw LocalLibrary.Problem.missing }
                if action == .back {
                    page.go(to: section, block: block)
                    dismiss()
                    return
                }
                let target: StudyCitationTarget
                if let selected { target = selected }
                else {
                    var frame = ResearchDialogue()
                    frame.question = question.trimmingCharacters(in: .whitespacesAndNewlines)
                    target = .draft(try episodes.saveStudyFrame(frame))
                }
                try await episodes.addCitation(reference, from: page, to: target, access: access)
                selected = target
                saved = true
                NotificationCenter.default.post(name: .readingCitationAdded, object: target.id)
            } catch { if !Task.isCancelled { failed = true } }
        }
    }

    private func current() async throws -> StudyCitation {
        try await episodes.citation(on: page, revision: revision, section: section, paragraph: paragraph,
                                    block: block, access: access)
    }

    @ViewBuilder private var selection: some View {
        StudyHeading(text: t("选择研究主题", "Choose a research topic"))
        if catalog.failed { FormWords(t("部分主题暂时无法核对。", "Some topics could not be verified.")) }
        ForEach(catalog.reports) { item in option(.report(item)) }
        ForEach(catalog.drafts) { item in option(.draft(item)) }
        if selected == nil {
            TextField(t("或新建研究主题", "Or create a topic"), text: $question, axis: .vertical)
                .textFieldStyle(.roundedBorder)
        }
        FormWords(t("仅保存在本机，打开时重新核对原文和权限。不会加入讨论或发送给模型。",
                    "Saved locally. Access and text are checked on opening. Nothing is sent to a discussion or model."))
        Button(selected == nil ? t("新建并加入研究材料", "Create and add to materials") : t("加入研究材料", "Add to research materials")) {
            action = .add
        }.buttonStyle(PrimaryButton()).disabled(selected == nil && question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    private func option(_ target: StudyCitationTarget) -> some View {
        let chosen = selected?.id == target.id
        return StudyLine(label: "", title: target.title, detail: target.detail(t), compact: true,
                         icon: chosen ? "checkmark.circle.fill" : "circle") {
            selected = chosen ? nil : target
        }.accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

/// The shelf is scoped to one saved topic. No excerpt is cached by the topic UI.
struct StudyReadingMaterials: View {
    let target: StudyCitationTarget
    @Environment(MobileSession.self) private var session
    @Environment(\.scenePhase) private var phase

    var body: some View {
        if phase == .active, let episodes = session.episodes, let access = episodes.citationAccess {
            CitationLink(episodes: episodes, access: access, target: target).id(target.id).id(access)
        }
    }
}

private struct CitationLink: View {
    let episodes: Episodes
    let access: Episodes.CitationAccess
    let target: StudyCitationTarget
    @ReadingLanguage private var t
    @State private var count = 0
    @State private var refresh = 0
    @State private var showing = false

    var body: some View {
        VStack(spacing: 0) {
            if count > 0 {
                Button { showing = true } label: {
                    StudyShortcut(title: t("研究材料 · 阅读引用", "Materials · Reading citations"),
                                  icon: "text.quote", value: String(count))
                }.buttonStyle(.plain)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .readingCitationAdded)) { change in
            if change.object as? String == target.id { refresh += 1 }
        }
        .task(id: refresh) {
            count = (try? await episodes.citations(for: target, access: access).count) ?? 0
        }
        .sheet(isPresented: $showing) {
            CitationReview(episodes: episodes, access: access, target: target)
                .modifier(ModalReadingTools())
        }
    }
}

private struct CitationReview: View {
    let episodes: Episodes
    let access: Episodes.CitationAccess
    let target: StudyCitationTarget
    @ReadingLanguage private var t
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.sparkMargin) private var margin
    @State private var references: [StudyCitationRow]?
    @State private var opening: StudyCitation?
    @State private var failed: Set<String> = []
    @State private var opened: StudyCitation?
    @State private var source: ReaderPage?

    private var available: Bool { phase == .active && access == episodes.citationAccess }

    var body: some View {
        NavigationStack {
            ScrollView {
                if available, let references, !references.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        StudyTitle(text: target.title)
                        StudyLabel(text: target.detail(t))
                        FormWords(t("仅供本机查证。改稿或失去权限后，需重新选择原段。",
                                    "For local verification. Re-select passages after an edit or access change."))
                        ForEach(references) { row in
                            let ref = row.reference
                            if let title = row.title, !failed.contains(ref.id) {
                                StudyLine(label: ref.location(t), title: title,
                                          detail: t("查证并打开原段", "Check and open passage"), compact: true) { opening = ref }
                            } else {
                                Note(text: t("原段已变化或不可用，请重新查证。", "Passage changed or unavailable. Check the source again."))
                            }
                        }
                    }.disabled(opening != nil).frame(maxWidth: 690, alignment: .leading).padding(margin)
                } else if available && references == nil {
                    ProgressView()
                } else {
                    Note(text: t("主题或资料不可用。", "Topic or material unavailable.")).padding(margin)
                }
            }
            .background(Color.tone(.paper))
            .navigationTitle(t("研究材料 · 阅读引用", "Reading citations")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(t("关闭", "Close")) { dismiss() } } }
            .navigationDestination(item: $source) { page in
                if available, let opened, episodes.matchesCitation(opened, on: page) {
                    ReaderView(page: page)
                } else {
                    Note(text: t("原段已变化或不可用，请重新查证。", "Passage changed or unavailable. Check the source again."))
                }
            }
            .task {
                references = (try? await episodes.reviewCitations(for: target, access: access)) ?? []
            }
            .task(id: opening) {
                guard let opening, available else { return }
                defer { self.opening = nil }
                do {
                    let page = try await episodes.openCitation(opening, in: target, access: access)
                    guard available, !Task.isCancelled else { return }
                    opened = opening
                    source = page
                } catch { if !Task.isCancelled { failed.insert(opening.id) } }
            }
        }
    }
}
