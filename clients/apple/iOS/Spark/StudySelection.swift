import SparkCore
import SparkMobile
import SwiftUI

struct StudySelection: View {
    let episodes: Episodes
    @Bindable var desk: StudyDesk
    @Environment(MobileSession.self) private var session
    @Environment(\.scenePhase) private var phase
    @Environment(\.locale) private var locale
    @Environment(\.sparkForm) private var form
    @StudyLanguage private var t
    @State private var sources = [Episodes.StudySource]()
    @State private var search = ""
    @State private var category = ""
    @State private var problem = ""
    @State private var limit = 60

    private var categories: [String] {
        let extra = Set(sources.map(\.category)).subtracting(CatalogShelf.categories).subtracting([""])
        return [""] + CatalogShelf.categories + extra.sorted()
    }

    private var visible: [Episodes.StudySource] {
        sources.filter { item in
            (category.isEmpty || category == item.category) &&
            (search.isEmpty || item.title.localizedCaseInsensitiveContains(search) || item.source.localizedCaseInsensitiveContains(search))
        }
    }
    private var available: Bool { phase == .active && session.episodes === episodes && session.current?.isLocal == true }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text(t("研究主题", "Topic")).font(.footnote).foregroundStyle(Color.tone(.muted))
                Text(verbatim: desk.frame.question.isEmpty ? t("从书架选材", "Choose sources") : desk.frame.question)
                    .font(.subheadline.weight(.medium)).lineLimit(2).foregroundStyle(Color.tone(.accent))
            }
            HStack(spacing: 10) {
                Image(.search).foregroundStyle(Color.tone(.muted)).accessibilityHidden(true)
                TextField(t("搜索标题或来源", "Title or source"), text: $search)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
            }
            .padding(.horizontal, 14).frame(minHeight: 46).background(Color.tone(.soft), in: Capsule())
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: form == .pad ? 12 : 0) {
                    ForEach(categories, id: \.self) { name in
                        CatalogPill(name.isEmpty ? t("全部", "All") : ShelfFilter(category: name).catalogTitle(locale),
                                    selected: category == name, padding: 6, tab: true) {
                            category = name
                            limit = 60
                        }
                    }
                }
            }
            if !problem.isEmpty { FormWords(problem) }
            let rows = visible
            if rows.isEmpty && !sources.isEmpty {
                Text(t("没有符合条件的资料", "No matching sources")).foregroundStyle(Color.tone(.muted))
            }
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(rows.prefix(limit)) { item in
                    let selected = desk.picks.contains { $0.id == item.id }
                    StudyLine(label: [item.category, item.source].filter { !$0.isEmpty }.joined(separator: " · "), title: item.title, compact: true,
                              icon: selected ? "checkmark.circle.fill" : "circle") { toggle(item) }
                        .disabled(desk.addingSource != nil)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                }
                if rows.count > limit {
                    Button(t("显示更多", "Show more")) { limit += 60 }.buttonStyle(RoomyButton())
                }
            }
        }
        .task(id: session.librarySync?.last) {
            do {
                let items = try await episodes.studySources()
                guard !Task.isCancelled, available else { return }
                sources = items
            } catch { problem = t("无法读取资料，请重试。", "Could not load sources.") }
        }
        .sheet(isPresented: $desk.showingBasket) {
            if available {
                VStack(spacing: 0) {
                    HStack {
                        StudyHeading(text: t("已选资料 · \(desk.picks.count)", "Selected · \(desk.picks.count)"))
                        Button(t("关闭", "Close"), systemImage: "xmark") { desk.showingBasket = false }
                            .labelStyle(.iconOnly).buttonStyle(RoomyButton())
                    }
                    ScrollView {
                        if desk.picks.isEmpty { FormWords(t("尚未选择资料。", "No sources selected.")) }
                        ForEach(desk.picks) { sample in
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                DisclosureGroup {
                                    ForEach(sample.paragraphs.indices, id: \.self) { n in
                                        Text(verbatim: sample.paragraphs[n]).passageFace().lineSpacing(5)
                                    }
                                } label: {
                                    Text(verbatim: sample.title).font(.callout).frame(maxWidth: .infinity, alignment: .leading)
                                }
                                Button(t("移除", "Remove")) { desk.picks.removeAll { $0.id == sample.id } }
                                    .buttonStyle(RoomyButton()).fixedSize()
                            }
                            StudyRule()
                        }
                    }
                    Button(t("继续选材", "Keep selecting")) { desk.showingBasket = false }
                        .buttonStyle(RoomyButton()).frame(maxWidth: .infinity, alignment: .leading)
                    StudyAcceptSelection(desk: desk, fullWidth: true)
                }
                .padding(.horizontal, 21).padding(.vertical, 12)
                .presentationDetents([.height(312), .large])
                .presentationBackground(Color.tone(.paper))
            }
        }
    }

    private func toggle(_ item: Episodes.StudySource) {
        if desk.picks.contains(where: { $0.id == item.id }) {
            desk.picks.removeAll { $0.id == item.id }
            return
        }
        guard available, desk.addingSource == nil else { return }
        desk.addingSource = item.id
        Task { @MainActor in
            defer { if desk.addingSource == item.id { desk.addingSource = nil } }
            do {
                let sample = try await episodes.studySelection(item)
                guard available, desk.choosingSources, desk.addingSource == item.id, !desk.picks.contains(where: { $0.id == item.id }) else { return }
                desk.picks.append(sample)
                problem = ""
            } catch { problem = t("原文不可用，请重新选择。", "Unavailable source. Select again.") }
        }
    }
}

struct StudySelectionBar: View {
    let desk: StudyDesk
    @StudyLanguage private var t

    var body: some View {
        HStack {
            Button { desk.showingBasket = true } label: {
                Label(t("已选 \(desk.picks.count) 篇", "\(desk.picks.count) selected"), systemImage: "arrow.up")
            }.buttonStyle(RoomyButton())
            Spacer()
            StudyAcceptSelection(desk: desk)
        }
        .padding(.vertical, 8)
        .overlay(alignment: .top) { StudyRule() }
    }
}

private struct StudyAcceptSelection: View {
    let desk: StudyDesk
    var fullWidth = false
    @StudyLanguage private var t

    var body: some View {
        Button {
            desk.acceptSelection = true
            desk.showingBasket = false
            desk.choosingSources = false
        } label: {
            Text(t("加入复盘", "Add to review")).frame(maxWidth: fullWidth ? .infinity : nil)
        }
        .buttonStyle(StudyAction())
        .disabled(desk.picks.isEmpty || desk.addingSource != nil)
    }
}
