import SwiftUI

struct LibraryList: View {
    @Environment(ReaderPreferences.self) private var prefs
    @Environment(EpisodeSupplementMenu.self) private var episodeMenu: EpisodeSupplementMenu?
    @Bindable var workspace: Workspace
    @Binding var position: String?
    let compact: Bool
    @FocusState private var searching: Bool
    @State private var filtering = false
    @State private var restoreSearchFocus = false
    var discover: ((ManagementRoute) -> Void)? = nil
    private var serviceLocation: ShelfServiceLocation { workspace.shelfServiceLocation }
    private var showsServiceResults: Bool { workspace.isLocal && !compact && serviceLocation != .local }
    private var hasSearch: Bool { !workspace.shelfQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var scoped: Bool { !Article.shelfTabs.contains(workspace.libraryScope) }
    private var filtered: Bool { workspace.place != "全部" || workspace.ownership != "全部" }

    var body: some View {
        GeometryReader { size in
            let wide = size.size.width >= 940
            VStack(alignment: .leading, spacing: 0) {
                if compact {
                    HStack {
                        Text("书架").font(.title2.bold())
                        Spacer()
                        Picker("分类", selection: $workspace.libraryScope) {
                            ForEach(Article.shelfTabs + (scoped ? [workspace.libraryScope] : []), id: \.self) { Text($0) }
                        }.secondaryPicker().labelsHidden().frame(width: 116)
                    }.padding(.bottom, 12)
                } else {
                    HStack {
                        Text(workspace.scopedFolder ?? (workspace.category || scoped ? workspace.libraryScope : "书架"))
                            .font(.system(size: 35, weight: .bold)).offset(y: -2).lineLimit(1).accessibilityAddTraits(.isHeader)
                        Spacer(minLength: 18)
                        HStack(spacing: 12) {
                            let prompt = ShelfPage.prompt(workspace.libraryScope)
                            ToolbarIcon(symbol: "magnifyingglass")
                            TextField(prompt, text: $workspace.shelfQuery, prompt: Text(prompt).foregroundColor(Theme.muted))
                                .textFieldStyle(.plain).focused($searching)
                                .accessibilityElement(children: .contain)
                                .accessibilityLabel(prompt)
                                .accessibilityIdentifier("library.search")
                                .accessibilityHint("按 Command K 搜索，按 Escape 清除或离开搜索")
                                .onExitCommand {
                                    if workspace.shelfQuery.isEmpty { searching = false }
                                    else { workspace.shelfQuery = "" }
                                }
                            if workspace.shelfQuery.isEmpty {
                                Text("⌘ K").font(.system(size: 12)).foregroundStyle(Theme.muted).accessibilityHidden(true)
                            } else {
                                Button("清空搜索", systemImage: "xmark.circle.fill") {
                                    workspace.shelfQuery = ""
                                    searching = true
                                }.labelStyle(.iconOnly).buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 12).frame(width: min(455, size.size.width * 0.49), height: 42)
                        .background(Theme.sidebar, in: .rect(cornerRadius: 10))
                        .overlay { RoundedRectangle(cornerRadius: 10).stroke(searching ? prefs.signal : Theme.rule) }
                    }.frame(minHeight: 45)
                    HStack(spacing: 6) {
                        SectionTabs(categories: Article.shelfTabs, choice: Binding(get: { workspace.libraryScope }, set: workspace.selectSearchCategory), inset: size.size.width > 1050 ? 10 : 7)
                            .disabled(showsServiceResults)
                        if workspace.isLocal && (!workspace.services.isEmpty || serviceLocation != .local) {
                            Spacer(minLength: 4)
                            Picker("位置", selection: $workspace.shelfServiceLocation) {
                                ForEach(ShelfServiceLocation.allCases.filter { location in
                                    location == .local || location == serviceLocation ||
                                        workspace.services.contains(where: location.includes)
                                }) { Text($0.rawValue).tag($0) }
                            }.secondaryPicker()
                            .fixedSize()
                            .accessibilityIdentifier("library.source")
                            .id(serviceLocation)
                        }
                        Button {
                            restoreSearchFocus = searching
                            filtering = true
                        } label: {
                            HStack {
                                ToolbarIcon(symbol: "slider.horizontal.3")
                                Text(filtered || workspace.catalog.view.filtered ? "已筛选" : "筛选")
                            }.foregroundStyle(prefs.accent).padding(8).contentShape(Rectangle())
                        }.buttonStyle(.plain).fixedSize().disabled(showsServiceResults)
                    }.sheet(isPresented: $filtering, onDismiss: {
                        if restoreSearchFocus { searching = true }
                    }) {
                        Group {
                            if workspace.category { ShelfFilters(ws: workspace) }
                            else { LibraryFilters(workspace: workspace) }
                        }.onExitCommand { filtering = false }
                    }.padding(.top, 23).padding(.bottom, 11)
                    Rectangle().fill(Theme.rule).frame(height: 1).padding(.bottom, workspace.category ? 26:20)
                }
                if !compact && workspace.category && !showsServiceResults {
                    ShelfPage(ws:workspace, width:size.size.width)
                        .id(workspace.libraryScope)
                } else { articleList(wide:wide) }
            }.padding(.horizontal, compact ? 15 : workspace.category ? min(56,max(28,(size.size.width + (wide ? 212 : 176))*0.037)) : wide ? 52 : 28).padding(.top, compact ? 15 : 36)
        }
        .onChange(of: workspace.shelfSearchRequest) { searching = true }
        .onDisappear { if !compact { workspace.shelfServiceLocation = .local } }
    }

    private func articleList(wide:Bool) -> some View {
        HStack(alignment: .top, spacing: wide ? 47 : 0) {
            if showsServiceResults {
                ShelfServiceResults(workspace: workspace, location: serviceLocation,
                                    returnToLocal: { workspace.shelfServiceLocation = .local })
                    .id(serviceLocation)
            } else {
                ScrollView {
                    LibraryResults(workspace: workspace, query: workspace.shelfQuery) { matches in
                        LazyVStack(alignment: .leading, spacing: 0) {
                            let items = workspace.filteredShelf(matches)
                            if !compact {
                                HStack {
                                    Text(hasSearch ? "\(items.count) 篇匹配资料　·" : "\(items.count) 篇资料　·")
                                    if workspace.libraryScope == "最近阅读" { Text("最近阅读") }
                                    else if workspace.isLocal {
                                        Menu(workspace.shelfOrder) {
                                            Picker("排序", selection: $workspace.shelfOrder) {
                                                ForEach(["最新在前","最早在前","按标题"], id: \.self) { Text($0) }
                                            }.secondaryPicker()
                                        }.menuStyle(.borderlessButton).fixedSize()
                                    } else { Text("最近更新") }
                                    if filtered { Text([workspace.place,workspace.ownership].filter { $0 != "全部" }.joined(separator: " · ")) }
                                    Spacer()
                                    if !wide { Button("本次复盘 \(workspace.selection.count)") { workspace.go(.review) }.buttonStyle(.link) }
                                }.font(.system(size: 12)).foregroundStyle(Theme.muted).frame(height: 24)
                            }
                            if workspace.articles.isEmpty && workspace.isLocal {
                                ContentUnavailableView("资料库里还没有笔记", systemImage: "folder",
                                    description: Text("在文件夹中添加 Markdown 后，按 ⌘R 刷新。"))
                            } else if items.isEmpty {
                                Text("没有匹配的资料").foregroundStyle(Theme.muted).padding(.vertical, 20)
                                Button(hasSearch ? "清空搜索" : "显示全部资料") {
                                    if hasSearch { workspace.shelfQuery = ""; searching = true }
                                    else { workspace.resetFilters(); workspace.libraryScope = "全部" }
                                }.buttonStyle(.link)
                            }
                            ForEach(items) { article in
                                if compact {
                                    ArticleRow(article: article, selected: workspace.selected?.id == article.id, compact: true) {
                                        workspace.select(article)
                                    }.id(article.id)
                                        .contextMenu {
                                            ShareArticleButton(ws: workspace, x: article)
                                            episodeMenu?.buttons(for: article, in: workspace)
                                        }
                                } else {
                                    ResultRow(workspace: workspace, article: article, picking: true).id(article.id)
                                        .contextMenu {
                                            ShelfFlags(ws: workspace, x: article)
                                            if let episodeMenu, !episodeMenu.actions(for: article, in: workspace).isEmpty {
                                                Divider()
                                                episodeMenu.buttons(for: article, in: workspace)
                                            }
                                        }
                                }
                            }
                        }.scrollTargetLayout()
                        .padding(.horizontal, compact ? 0 : 12)
                    }
                }
                .padding(.horizontal, compact ? 0 : -12)
                .scrollPosition(id: $position, anchor: .top).scrollIndicators(.never)
                .onChange(of: workspace.libraryScope) { position = nil }
                .onChange(of: workspace.shelfQuery) { position = nil }
                .onChange(of: workspace.place) { position = nil }
                .onChange(of: workspace.ownership) { position = nil }
                .onChange(of: workspace.shelfOrder) { position = nil }
            }
            if wide && !compact {
                ScrollView { rail }.frame(width: 264).scrollIndicators(.never)
            }
        }
    }

    private var rail: some View {
        let empty = workspace.selection.isEmpty
        return VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: empty ? 12 : 15) {
                HStack {
                    SparkMark().fill(prefs.signal).frame(width: 19,height: 19)
                    Text("本次复盘").font(.system(size: 16, weight: .bold))
                    Spacer()
                    if !workspace.selection.isEmpty { Text("\(workspace.selection.count)") }
                }
                if workspace.selection.isEmpty {
                    Text("点文章旁的 ＋，加入本次复盘。")
                        .foregroundStyle(Theme.muted).lineSpacing(4)
                } else {
                    ForEach(workspace.selectedMaterials) { article in
                        HStack {
                            Text(article.title).lineLimit(2)
                            Spacer()
                            MaterialButton(workspace: workspace, article: article)
                        }
                    }
                    Button("开始复盘") { workspace.go(.review) }.buttonStyle(.borderedProminent)
                    if workspace.isLocal {
                        Button("加入研究项目…") { workspace.research.capture = .init(articles: workspace.selectedMaterials) }.buttonStyle(.link)
                    }
                }
            }
            .padding(empty ? 0 : 20)
            .padding(.bottom, empty ? 22 : 0)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(empty ? Color.clear : Theme.sidebar, in: .rect(cornerRadius: 15))
            .overlay(alignment: .bottom) { if empty { Rectangle().fill(Theme.rule).frame(height: 1) } }
            if let continuation = workspace.shelfContinuation() {
                ShelfContinuation(workspace: workspace, article: continuation, compact: true).padding(.top, empty ? -4 : 0)
            }
            if let local = workspace.local {
                Divider()
                Text("本机资料库").font(.headline)
                Text(local.location.folder.lastPathComponent).lineLimit(2)
                Text("本机 · \(local.articles.count) 篇资料").foregroundStyle(Theme.muted)
                if local.skipped > 0 { Text("已跳过 \(local.skipped) 项").foregroundStyle(Theme.muted) }
            }
            if let discover {
                Divider().padding(.vertical, -3)
                Text("发现").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.muted)
                ForEach([ManagementRoute.subscriptions, .square], id: \.self) { route in
                    let name = route == .subscriptions ? "公共订阅" : "广场"
                    HStack(spacing: 10) {
                        ToolbarIcon(symbol: route == .subscriptions ? "今天" : "我的")
                        Text(name)
                        Spacer()
                    }
                    .frame(minHeight: 26).accessibilityHidden(true)
                    .overlay {
                        ProfileRowButton(title: name, help: nil, id: "shelf.discover." + name) { discover(route) }
                    }
                }
            }
        }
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

private struct LibraryFilters: View {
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

/// 搜索大库时避免在主线程逐篇匹配。更换关键词或刷新资料库后丢弃旧结果。
struct LibraryResults<Content: View>: View {
    let workspace: Workspace
    let query: String
    @ViewBuilder let content: ([Article]) -> Content
    @State private var result: (Key, [Article])?
    @State private var failed: Key?
    @State private var attempt = 0
    private struct Key: Equatable {
        let generation: UUID
        let text: String
        let change: UUID?
        let attempt: Int
    }

    var body: some View {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if let library = workspace.local, !text.isEmpty {
            let key = Key(generation: library.generation, text: text, change: workspace.jobs?.organization.history.first?.id, attempt: attempt)
            Group {
                if let result, result.0 == key { content(result.1) }
                else if failed == key {
                    ContentUnavailableView {
                        Label("无法搜索资料", systemImage: "magnifyingglass")
                    } actions: {
                        Button("重试") { attempt += 1 }
                    }
                } else { ProgressView("正在搜索…").controlSize(.small).padding().frame(maxWidth: .infinity) }
            }
            .task(id: key) {
                do {
                    let rows = try await workspace.libraryMatches(text, in: library)
                    try Task.checkCancellation()
                    result = (key, rows)
                    failed = nil
                } catch {
                    if !Task.isCancelled { failed = key }
                }
            }
        } else {
            content(text.isEmpty ? workspace.articles : workspace.articles.filter { $0.matches(text) })
        }
    }
}

extension Workspace {
    func selectSearchCategory(_ category: String) {
        let query = shelfQuery
        libraryScope = category
        shelfQuery = query
    }

    func libraryMatches(_ text:String,in library:LocalLibrary) async throws -> [Article] {
        let ids=Set(try await library.matching(text).map(\.id))
        try Task.checkCancellation()
        return articles.filter { ids.contains($0.id) || $0.tags.contains(where:{$0.localizedCaseInsensitiveContains(text)}) }
    }
}
