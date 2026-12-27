import SwiftUI

/// The narrow list beside an open article.
struct LibraryList: View {
    @Environment(EpisodeSupplementMenu.self) private var episodeMenu: EpisodeSupplementMenu?
    @Bindable var workspace: Workspace
    @Binding var position: String?

    private var hasSearch: Bool { !workspace.shelfQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                let scope = workspace.libraryScope
                let own = Article.sidebarShelves.contains(scope)
                Text(own ? scope : "书架").font(.title2.bold())
                Spacer()
                if !own {
                    Picker("分类", selection: $workspace.libraryScope) {
                        ForEach(Article.shelfTabs + (Article.shelfTabs.contains(scope) ? [] : [scope]), id: \.self) { Text($0) }
                    }.secondaryPicker().labelsHidden().frame(width: 116)
                }
            }.padding(.bottom, 12)
            ScrollView {
                LibraryResults(workspace: workspace, query: workspace.shelfQuery) { matches in
                    LazyVStack(alignment: .leading, spacing: 0) {
                        let items = workspace.filteredShelf(matches)
                        if workspace.articles.isEmpty && workspace.isLocal {
                            ContentUnavailableView("资料库里还没有笔记", systemImage: "folder",
                                description: Text("在文件夹中添加 Markdown 后，按 ⌘R 刷新。"))
                        } else if items.isEmpty {
                            Text("没有匹配的资料").foregroundStyle(Theme.muted).padding(.vertical, 20)
                            Button(hasSearch ? "清空搜索" : "显示全部资料") {
                                if hasSearch { workspace.shelfQuery = "" }
                                else { workspace.resetFilters(); workspace.libraryScope = "全部" }
                            }.buttonStyle(.link)
                        }
                        ForEach(items) { article in
                            ArticleRow(article: article, selected: workspace.selected?.id == article.id, compact: true) {
                                workspace.select(article)
                            }.id(article.id)
                                .contextMenu {
                                    ShareArticleButton(ws: workspace, x: article)
                                    episodeMenu?.buttons(for: article, in: workspace)
                                    TrashArticleButton(ws: workspace, x: article)
                                }
                        }
                    }.scrollTargetLayout()
                }
            }
            .scrollPosition(id: $position, anchor: .top).scrollIndicators(.never)
            .onChange(of: workspace.libraryScope) { position = nil }
            .onChange(of: workspace.shelfQuery) { position = nil }
            .onChange(of: workspace.place) { position = nil }
            .onChange(of: workspace.ownership) { position = nil }
            .onChange(of: workspace.shelfOrder) { position = nil }
        }.padding(.horizontal, 15).padding(.top, 15)
    }
}

struct LibraryFilterSelection: Equatable {
    var ownership = "全部"
    var place = "全部"

    @MainActor
    init(_ workspace: Workspace) {
        ownership = workspace.ownership
        place = workspace.place
    }

    init() {}

    @MainActor func apply(to workspace: Workspace) {
        workspace.ownership = ownership
        workspace.place = place
    }
}

struct LibraryFilters: View {
    let workspace: Workspace
    @Environment(ReaderPreferences.self) private var prefs
    @Environment(\.dismiss) private var dismiss
    @State private var draft: LibraryFilterSelection

    init(workspace: Workspace) {
        self.workspace = workspace
        _draft = State(initialValue: LibraryFilterSelection(workspace))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("筛选资料").font(.title3.bold()).accessibilityAddTraits(.isHeader)
            Divider()
            Picker("资料归属", selection: $draft.ownership) {
                ForEach(workspace.isLocal ? ["全部", "仅自己"] : ["全部", "仅自己", "与我共享", "公共订阅"], id: \.self) { Text($0) }
            }.secondaryPicker()
            if !workspace.isLocal {
                Divider()
                Picker("存储位置", selection: $draft.place) {
                    ForEach(["全部"] + Article.places, id: \.self) { Text($0) }
                }.secondaryPicker()
            }
            Divider()
            Text("筛选会保留关键词、分类和复盘选材。").font(.callout).foregroundStyle(Theme.muted)
            Button("重置归属和位置") { draft = LibraryFilterSelection() }.buttonStyle(.link)
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("应用筛选") { draft.apply(to: workspace); dismiss() }
                    .buttonStyle(.borderedProminent).tint(prefs.control).keyboardShortcut(.defaultAction)
            }.padding(.top, 10)
        }.padding(26).frame(width: 460).background(Theme.paper)
    }
}

enum SearchPhase {
    case ready([Article]), searching, failed(retry: () -> Void)
}

/// 搜索大库时避免在主线程逐篇匹配。更换关键词或刷新资料库后丢弃旧结果。
/// `content` 只能是一个视图，任务挂在它上面。
struct LibrarySearch<Content: View>: View {
    let workspace: Workspace
    let query: String
    @ViewBuilder let content: (SearchPhase) -> Content
    @State private var result: (Key, [Article])?
    @State private var failed: Key?
    @State private var attempt = 0
    private struct Key: Equatable {
        let generation: UUID
        let text: String
        let change: UUID?
        let attempt: Int
        /// A category is also searched by its shows and speakers, so another one is another search.
        let scope: [String]
    }

    var body: some View {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = workspace.local.map {
            Key(generation: $0.generation, text: text, change: workspace.jobs?.organization.history.first?.id, attempt: attempt,
                scope: [workspace.libraryScope, workspace.place, workspace.ownership])
        }
        content(phase(text, key))
            .task(id: key) {
                guard let library = workspace.local, let key, !text.isEmpty else { return }
                do {
                    let rows = try await workspace.libraryMatches(text, in: library)
                    try Task.checkCancellation()
                    result = (key, rows)
                    failed = nil
                } catch {
                    if !Task.isCancelled { failed = key }
                }
            }
    }

    private func phase(_ text: String, _ key: Key?) -> SearchPhase {
        guard let key, !text.isEmpty else {
            return .ready(text.isEmpty ? workspace.articles : workspace.articles.filter { $0.matches(text) })
        }
        if let result, result.0 == key { return .ready(result.1) }
        return failed == key ? .failed(retry: { attempt += 1 }) : .searching
    }
}

struct LibraryResults<Content: View>: View {
    let workspace: Workspace
    let query: String
    @ViewBuilder let content: ([Article]) -> Content

    var body: some View {
        LibrarySearch(workspace: workspace, query: query) { phase in
            VStack(spacing: 0) {
                if case .ready(let matches) = phase { content(matches) } else { SearchWait(phase: phase) }
            }
        }
    }
}

/// Stands in for the results that are not there yet.
struct SearchWait: View {
    let phase: SearchPhase

    var body: some View {
        if case .failed(let retry) = phase {
            ContentUnavailableView {
                Label("无法搜索资料", systemImage: "magnifyingglass")
            } actions: {
                Button("重试", action: retry)
            }
        } else { ProgressView("正在搜索…").controlSize(.small).padding().frame(maxWidth: .infinity) }
    }
}

extension Workspace {
    func selectSearchCategory(_ category: String) {
        let query = shelfQuery
        libraryScope = category
        shelfQuery = query
    }

    func libraryMatches(_ text:String,in library:LocalLibrary) async throws -> [Article] {
        var ids=Set(try await library.matching(text).map(\.id))
        // A category is also searched by its shows, speakers, venues and series.
        if category { ids.formUnion(try await ShelfPage.search(categoryItems,text)) }
        try Task.checkCancellation()
        return articles.filter { ids.contains($0.id) || $0.tags.contains(where:{$0.localizedCaseInsensitiveContains(text)}) }
    }
}
