import SparkCore
import SparkMobile
import SwiftUI

/// Everything that a source has, also from before the subscription, to choose what to collect and to process.
struct SubscriptionCatalogueView: View {
    let subscriptions: Subscriptions
    let id: Feed.ID
    @StudyLanguage private var t
    @Environment(MobileSession.self) private var session
    @Environment(\.sparkMargin) private var margin
    @State private var catalogue: Subscriptions.Catalogue?
    @State private var problem: String?
    @State private var message: String?
    @State private var words = ""
    @State private var selected = Set<Subscriptions.Entry.ID>()
    @State private var collecting = false
    /// The articles that a summary was asked for.
    @State private var wanted: [String]?
    @State private var retry = 0
    @State private var handoff: BatchRequest?

    private var feed: Feed? { subscriptions.feeds.first { $0.id == id } }

    private var shown: [Subscriptions.Entry] {
        let query = words.trimmingCharacters(in: .whitespacesAndNewlines)
        let all = catalogue?.entries ?? []
        return query.isEmpty ? all : all.filter { $0.title.localizedCaseInsensitiveContains(query) }
    }

    private var chosen: [Subscriptions.Entry] { (catalogue?.entries ?? []).filter { selected.contains($0.id) } }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if let problem {
                    Note(text: problem, action: (t("重试", "Retry"), { retry += 1 }))
                } else if let catalogue {
                    head(catalogue)
                    ForEach(shown) { entry in
                        row(entry)
                        SubscriptionPaneRule()
                    }
                    if shown.isEmpty { AccountNote(t("没有符合的内容。", "Nothing matches.")).padding(.vertical, 12) }
                } else {
                    ProgressView(t("正在读取完整清单…", "Reading the whole list…")).frame(maxWidth: .infinity, minHeight: 120)
                }
            }
            .padding(.horizontal, margin)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { if !selected.isEmpty { actions } }
        .scrollDismissesKeyboard(.interactively)
        .background(Color.tone(.paper))
        .sparkDetailColumn()
        .tint(Color.tone(.accent))
        .navigationTitle(feed?.title ?? t("全部内容", "Everything"))
        .navigationBarTitleDisplayMode(.inline)
        .modifier(SummaryQuestion(wanted: $wanted))
        .batchHandoff($handoff) { said in
            message = said
            selected = []
        }
        .task(id: retry) {
            // Coming back to this page keeps the list and what was chosen.
            guard catalogue == nil else { return }
            problem = nil
            do {
                let found = try await subscriptions.catalogue(of: id)
                if !Task.isCancelled { catalogue = found }
            } catch {
                if !Task.isCancelled { problem = error.localizedDescription }
            }
        }
    }

    @ViewBuilder private func head(_ catalogue: Subscriptions.Catalogue) -> some View {
        let collected = catalogue.entries.filter(\.isCollected).count
        AccountNote(t("共 \(catalogue.entries.count) 项，已收 \(collected) 项", "\(catalogue.entries.count) items, \(collected) in library"))
        if catalogue.isPartial {
            Note(text: t("清单不完整，只列出这次读到的部分。", "The list is incomplete. Only what could be read is shown."))
        }
        TextField(t("按标题查找", "Search titles"), text: $words)
            .padding(.horizontal, 13).frame(minHeight: 46)
            .background(Color.tone(.side), in: RoundedRectangle(cornerRadius: 12))
            .padding(.vertical, 6)
        let open = Set(shown.filter { !$0.isCollected }.map(\.id))
        let all = !open.isEmpty && open.isSubset(of: selected)
        Button(all ? t("取消全选", "Clear selection") : t("全选未收的 \(open.count) 项", "Select \(open.count) not in library")) {
            if all { selected.subtract(open) } else { selected.formUnion(open) }
        }
        .buttonStyle(RoomyButton()).disabled(open.isEmpty)
        if let message { AccountNote(message).padding(.bottom, 8) }
    }

    private func row(_ entry: Subscriptions.Entry) -> some View {
        let checked = selected.contains(entry.id)
        return Button {
            if checked { selected.remove(entry.id) } else { selected.insert(entry.id) }
        } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                    .font(.title3).foregroundStyle(Color.tone(checked ? .accent : .muted))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: entry.title).font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.tone(entry.isCollected ? .muted : .ink))
                    let facts = [entry.published?.formatted(date: .abbreviated, time: .omitted),
                                 entry.isCollected ? t("已收", "In library") : nil].compactMap { $0 }.joined(separator: " · ")
                    if !facts.isEmpty { Text(verbatim: facts).font(.footnote).foregroundStyle(Color.tone(.muted)) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .multilineTextAlignment(.leading)
            }
            .padding(.vertical, 10)
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(checked ? .isSelected : [])
    }

    private var actions: some View {
        HStack(spacing: 10) {
            Button(t("收进书架 · \(selected.count)", "Collect \(selected.count)")) { collect(thenProcess: false) }
                .buttonStyle(RoomyButton())
            if session.episodes != nil {
                Button(t("收录并整理", "Collect and process")) { collect(thenProcess: true) }
                    .buttonStyle(SubscriptionAction())
            }
        }
        .disabled(collecting)
        .padding(.horizontal, margin)
        .padding(.vertical, 8)
        .background(Color.tone(.paper))
    }

    private func collect(thenProcess: Bool) {
        guard !collecting, let connection = session.local, session.current === connection else { return }
        let picks = chosen
        // Asked before anything is collected: a large batch is not done here at all.
        if BatchLimit.isLarge(picks.count, on: batchDevice) {
            let found = subscriptions.batchItems(picks, of: id)
            handoff = BatchRequest(items: found.items, action: thenProcess ? .process : .collect, unable: found.unable)
            return
        }
        collecting = true
        message = nil
        Task {
            defer { collecting = false }
            let done = await subscriptions.collect(picks, of: id)
            catalogue?.markCollected(done.taken)
            selected.subtract(done.taken)
            var parts = [done.created > 0 ? t("收进书架 \(done.created) 项", "\(done.created) collected")
                         : done.taken.isEmpty ? t("没有收进书架", "Nothing was collected")
                         : t("所选内容已经在书架里", "The selection is already in the library")]
            if done.left > 0 { parts.append(t("\(done.left) 项在废纸篓里，没有收", "\(done.left) in the trash were left out")) }
            if let problem = subscriptions.problem { parts.append(problem) }
            message = parts.joined(separator: t("；", "; "))
            guard thenProcess, !done.articles.isEmpty, session.current === connection else { return }
            let said = message
            message = t("正在读取正文…", "Reading the articles…")
            await subscriptions.readPages(of: done.articles)
            message = said
            // The question says how many go to which model before anything is sent.
            if session.current === connection { wanted = done.articles }
        }
    }
}
