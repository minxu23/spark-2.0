import SwiftUI

struct LibraryList: View {
    @Environment(ReaderPreferences.self) private var prefs
    @Bindable var workspace: Workspace
    @Binding var position: String?
    let compact: Bool
    @FocusState private var searching: Bool
    @State private var filtering = false
    @State private var discovery: String?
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
                        }.labelsHidden().frame(width: 116)
                    }.padding(.bottom, 12)
                } else {
                    HStack {
                        Text(workspace.scopedFolder ?? (workspace.category || scoped ? workspace.libraryScope : "书架"))
                            .font(.system(size: 35, weight: .bold)).offset(y: -2).lineLimit(1).accessibilityAddTraits(.isHeader)
                        Spacer(minLength: 18)
                        HStack(spacing: 12) {
                            ToolbarIcon(symbol: "magnifyingglass")
                            TextField("", text: $workspace.shelfQuery, prompt: Text(ShelfPage.prompt(workspace.libraryScope)).foregroundColor(Theme.muted))
                                .textFieldStyle(.plain).focused($searching)
                                .accessibilityElement(children: .contain)
                                .accessibilityLabel(ShelfPage.prompt(workspace.libraryScope))
                                .accessibilityIdentifier("library.search")
                                .accessibilityHint("按 Command K 搜索，按 Escape 清除或离开搜索")
                                .onExitCommand {
                                    if workspace.shelfQuery.isEmpty { searching = false }
                                    else { workspace.shelfQuery = "" }
                                }
                            if workspace.shelfQuery.isEmpty {
                                Text("⌘ K").font(.system(size: 12)).foregroundStyle(Theme.muted)
                            } else {
                                Button("清空搜索", systemImage: "xmark.circle.fill") { workspace.shelfQuery = "" }
                                    .labelStyle(.iconOnly).buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 12).frame(width: min(455, size.size.width * 0.49), height: 42)
                        .background(Theme.sidebar, in: .rect(cornerRadius: 10))
                        .overlay { RoundedRectangle(cornerRadius: 10).stroke(searching ? prefs.signal : Theme.rule) }
                    }.frame(minHeight: 45)
                    HStack(spacing: 6) {
                        SectionTabs(categories: Article.shelfTabs, choice: $workspace.libraryScope, inset: size.size.width > 1050 ? 10 : 7)
                        Button {
                            filtering.toggle()
                        } label: {
                            HStack {
                                ToolbarIcon(symbol: "slider.horizontal.3")
                                Text(filtered || workspace.catalog.view.filtered ? "已筛选" : "筛选")
                            }.foregroundStyle(prefs.accent).padding(8).contentShape(Rectangle())
                        }.buttonStyle(.plain).popover(isPresented: $filtering) { if workspace.category { ShelfFilters(ws:workspace) } else { filters } }
                    }.padding(.top, 23).padding(.bottom, 11)
                    Rectangle().fill(Theme.rule).frame(height: 1).padding(.bottom, workspace.category ? 26:20)
                }
                if !compact && workspace.category {
                    ShelfPage(ws:workspace, width:size.size.width)
                        .id(workspace.libraryScope)
                } else { articleList(wide:wide) }
            }.padding(.horizontal, compact ? 15 : workspace.category ? min(56,max(28,(size.size.width + (wide ? 212 : 176))*0.037)) : wide ? 52 : 28).padding(.top, compact ? 15 : 36)
        }
        .onChange(of: workspace.shelfSearchRequest) { searching = true }
    }

    private func articleList(wide:Bool) -> some View {
                HStack(alignment: .top, spacing: wide ? 47 : 0) {
                    ScrollView {
                        LibraryResults(workspace: workspace, query: workspace.shelfQuery) { matches in
                            LazyVStack(alignment: .leading, spacing: 0) {
                                let items = workspace.filteredShelf(matches)
                                if !compact {
                                    HStack {
                                        Text("\(items.count) 篇资料　·")
                                        if workspace.libraryScope == "最近阅读" { Text("最近阅读") }
                                        else if workspace.isLocal {
                                            Menu(workspace.shelfOrder) {
                                                Picker("排序", selection: $workspace.shelfOrder) {
                                                    ForEach(["最新在前","最早在前","按标题"], id: \.self) { Text($0) }
                                                }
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
                                    Button("显示全部资料") { workspace.resetFilters(); workspace.libraryScope = "全部" }
                                }
                                ForEach(items) { article in
                                    if compact {
                                        ArticleRow(article: article, selected: workspace.selected?.id == article.id, compact: true) {
                                            workspace.select(article)
                                        }.id(article.id)
                                    } else {
                                        ResultRow(workspace: workspace, article: article, picking: true).id(article.id)
                                            .contextMenu {
                                                ShelfFlags(ws: workspace, x: article)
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
                    if wide && !compact {
                        ScrollView { rail }.frame(width: 264).scrollIndicators(.never)
                    }
                }
    }

    private var filters: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("筛选资料").font(.headline)
            Picker("位置", selection: $workspace.place) {
                ForEach(["全部"] + (workspace.isLocal ? ["本机"] : Article.places), id: \.self) { Text($0) }
            }
            Picker("归属", selection: $workspace.ownership) {
                ForEach(workspace.isLocal ? ["全部","仅自己"] : ["全部","仅自己","与我共享","公共订阅"], id: \.self) { Text($0) }
            }
            HStack {
                Button("清除筛选") { workspace.place = "全部"; workspace.ownership = "全部" }
                Spacer()
                Button("显示 \(workspace.shelfItems.count) 篇") { filtering = false }.keyboardShortcut(.defaultAction)
            }
        }.padding(18).frame(width: 290)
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
                }
            }
            .padding(empty ? 0 : 20)
            .padding(.bottom, empty ? 22 : 0)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(empty ? Color.clear : Theme.sidebar, in: .rect(cornerRadius: 15))
            .overlay(alignment: .bottom) { if empty { Rectangle().fill(Theme.rule).frame(height: 1) } }
            if workspace.canResume { ContinueReading(workspace: workspace, compact: true).padding(.top, empty ? -4 : 0) }
            if let local = workspace.local {
                Divider()
                Text("本机资料库").font(.headline)
                Text(local.location.folder.lastPathComponent).lineLimit(2)
                Text("本机 · \(local.articles.count) 篇资料").foregroundStyle(Theme.muted)
                if local.skipped > 0 { Text("已跳过 \(local.skipped) 项").foregroundStyle(Theme.muted) }
            } else {
                Divider().padding(.vertical, -3)
                Text("发现").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.muted)
                ForEach(["公共订阅","广场"], id: \.self) { name in
                    Button {
                        discovery = name
                    } label: {
                        HStack(spacing: 10) { ToolbarIcon(symbol: name == "公共订阅" ? "今天" : "我的"); Text(name) }
                            .padding(.leading, 4).padding(.top, -7)
                    }.buttonStyle(.plain)
                    .popover(isPresented: Binding(get: { discovery == name }, set: { if !$0 { discovery = nil } })) {
                        VStack(alignment: .leading,spacing: 14) {
                            Text(name + " · 示例").font(.headline)
                            ForEach(Article.shelf.filter { $0.ownership == (name == "公共订阅" ? "公共订阅" : "与我共享") }) { article in
                                Button(article.title) { discovery = nil; workspace.open(article) }.buttonStyle(.link)
                            }
                        }.padding(20)
                    }
                }
            }
        }
    }
}

/// 搜索大库时避免在主线程逐篇匹配。更换关键词或刷新资料库后丢弃旧结果。
struct LibraryResults<Content: View>: View {
    let workspace: Workspace
    let query: String
    @ViewBuilder let content: ([Article]) -> Content
    @State private var result: (Key, [Article])?
    private struct Key: Equatable {
        let generation: UUID
        let text: String
        let change: UUID?
    }

    var body: some View {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if let library = workspace.local, !text.isEmpty {
            let key = Key(generation: library.generation, text: text, change:workspace.jobs?.organization.history.first?.id)
            Group {
                if let result, result.0 == key { content(result.1) }
                else { ProgressView("正在搜索…").controlSize(.small).padding() }
            }
            .task(id: key) {
                guard let rows = try? await workspace.libraryMatches(text,in:library), !Task.isCancelled else {return}
                result = (key,rows)
            }
        } else {
            content(text.isEmpty ? workspace.articles : workspace.articles.filter { $0.matches(text) })
        }
    }
}

extension Workspace {
    func libraryMatches(_ text:String,in library:LocalLibrary) async throws -> [Article] {
        let ids=Set(try await library.matching(text).map(\.id))
        try Task.checkCancellation()
        return articles.filter { ids.contains($0.id) || $0.tags.contains(where:{$0.localizedCaseInsensitiveContains(text)}) }
    }
}
