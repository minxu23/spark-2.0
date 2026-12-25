import SwiftUI

enum ShelfServiceLocation: String, CaseIterable, Identifiable, Sendable {
    case local = "本机"
    case team = "Spark Team"
    case cloud = "云端"

    var id: Self { self }

    func includes(_ link: ServiceLink) -> Bool {
        switch self {
        case .local: false
        case .team: link.info.service == "team"
        case .cloud: link.info.service == "cloud"
        }
    }
}

@MainActor
struct ShelfServiceResults: View {
    let workspace: Workspace
    /// None shows what others share, from every connected service.
    let location: ShelfServiceLocation?
    let returnToLocal: () -> Void

    @State private var request: ShelfServiceSearch?
    @State private var panel: String?
    @State private var ownership = "全部"

    private var links: [ServiceLink] { location.map { workspace.services.filter($0.includes) } ?? workspace.services }
    private var sessions: [UUID] { links.compactMap { workspace.serviceDraftSession(for: $0) } }
    private var query: String { workspace.shelfQuery.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// The words for what others share stay on this Mac. They only narrow the list.
    private var sent: String { location == nil ? "" : query }
    private var active: ShelfServiceSearch? {
        guard request?.query == sent, request?.sessions == sessions else { return nil }
        return request
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let location { HStack {
                Text(location.rawValue).font(.headline).accessibilityAddTraits(.isHeader)
                Button("清除位置筛选", systemImage: "xmark") { returnToLocal() }
                    .labelStyle(.iconOnly).buttonStyle(.plain)
                Spacer()
                Button(links.isEmpty ? "连接服务…" : "统一搜索…") {
                    panel = links.isEmpty ? "连接" : "统一搜索"
                }.buttonStyle(.link)
            } }
            if links.isEmpty {
                ContentUnavailableView("尚未连接" + (location?.rawValue ?? "服务"), systemImage: "network")
            } else if let active, let opening = active.opening {
                detail(active, opening: opening)
            } else if location == nil {
                if let active { rows(active) }
            } else {
                HStack {
                    Button(query.isEmpty ? "查看此位置的资料" : "搜索此位置") {
                        request = ShelfServiceSearch(query: query, sessions: sessions)
                    }.buttonStyle(.borderedProminent)
                    Picker("归属", selection: $ownership) {
                        ForEach(["全部", "仅自己", "与我共享"], id: \.self) { Text($0) }
                    }.secondaryPicker().pickerStyle(.segmented).fixedSize()
                }
                Text("按位置和归属浏览。搜索会把当前关键词发给此位置。返回本机后可继续使用原分类与选材。")
                    .font(.caption).foregroundStyle(.secondary)
                if let active {
                    rows(active)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .sheet(isPresented: Binding(get: { panel != nil }, set: { if !$0 { panel = nil } })) {
            if let panel { ServicePanel(workspace: workspace, initialTab: panel) }
        }
        .task(id: active?.id) {
            if let active { await active.run(in: links) }
        }
        .onAppear { showShared() }
        .onChange(of: sent) { request = nil }
        .onChange(of: sessions) {
            request = nil
            showShared()
        }
        .onDisappear { request = nil }
    }

    private func showShared() {
        if location == nil, !links.isEmpty { request = ShelfServiceSearch(query: "", sessions: sessions) }
    }

    private func rows(_ search: ShelfServiceSearch) -> some View {
        let hits = search.results.hits.filter {
            location == nil ? !$0.isOwned && (query.isEmpty || $0.doc.title.localizedCaseInsensitiveContains(query))
                : ownership == "全部" || $0.isOwned == (ownership == "仅自己")
        }
        return VStack(alignment: .leading, spacing: 8) {
            if search.loading { ProgressView("正在查询…").controlSize(.small) }
            if !search.results.unavailable.isEmpty {
                Text("部分空间无法访问，已隐藏该空间的结果。").foregroundStyle(.secondary)
            }
            if let readError = search.readError { Text(readError).foregroundStyle(.secondary) }
            Text(hits.isEmpty && !search.loading ? (location == nil && query.isEmpty ? "暂无文章" : "没有匹配的资料") : "\(hits.count) 篇资料")
                .font(.caption).foregroundStyle(.secondary)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(hits) { hit in
                        let attribution = hit.isOwned ? hit.link.label + " · 我的资料" :
                            hit.link.label + " · " + hit.doc.owner + " 分享 · 仅阅读"
                        Button {
                            search.open(hit)
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(verbatim: hit.doc.title).font(.headline)
                                Text(attribution).font(.caption).foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        .accessibilityLabel(Text(verbatim: hit.doc.title))
                        .accessibilityValue(Text(verbatim: attribution))
                        Divider()
                    }
                }
            }
        }
    }

    private func detail(_ search: ShelfServiceSearch, opening: ShelfServiceSearch.Opening) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(location == nil ? "返回清单" : "返回位置结果") { search.close() }.buttonStyle(.link)
            if let document = search.document {
                Text(verbatim: document.title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Text("远端正文预览").foregroundStyle(.secondary)
                ScrollView {
                    Text(verbatim: document.body ?? "").textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else { ProgressView("正在核验并打开…") }
        }
        .task(id: opening.id) { await search.read(opening) }
    }
}

@MainActor
@Observable
final class ShelfServiceSearch {
    struct Opening {
        let id = UUID()
        let hit: ServiceSearchResults.Hit
    }

    let id = UUID()
    let query: String
    let sessions: [UUID]
    private(set) var results = ServiceSearchResults()
    private(set) var opening: Opening?
    private(set) var document: ServiceConnection.Document?
    private(set) var readError: String?
    private var pending: Int?
    var loading: Bool { pending != 0 }

    init(query: String, sessions: [UUID]) {
        self.query = query
        self.sessions = sessions
    }

    func open(_ hit: ServiceSearchResults.Hit) {
        guard results.contains(hit) else { return }
        opening = Opening(hit: hit)
        document = nil
        readError = nil
    }

    func close() {
        opening = nil
        document = nil
    }

    func read(_ attempt: Opening) async {
        guard isCurrent(attempt) else { return }
        let hit = attempt.hit
        do {
            let versions = try await ServiceSearchResults.visibleVersions([hit.doc.id], on: hit.link)
            guard isCurrent(attempt) else { return }
            try hit.checkVersion(versions)
            let body = try await hit.readCurrent()
            guard isCurrent(attempt) else { return }
            document = body
        } catch {
            guard isCurrent(attempt) else { return }
            if !results.invalidate(hit, after: error) { results.remove(hit) }
            close()
            readError = "正文无法核验，请重新搜索。"
        }
    }

    private func isCurrent(_ attempt: Opening) -> Bool {
        !Task.isCancelled && opening?.id == attempt.id && results.contains(attempt.hit)
    }

    func run(
        in links: [ServiceLink],
        waitForRecheck: @escaping @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(5)) }
    ) async {
        guard pending == nil, !Task.isCancelled else { return }
        pending = links.count
        await withTaskGroup(of: Void.self) { group in
            for link in links {
                group.addTask { await self.searchAndRecheck(link, waitForRecheck: waitForRecheck) }
            }
        }
    }

    private func searchAndRecheck(_ link: ServiceLink, waitForRecheck: @Sendable () async throws -> Void) async {
        guard !Task.isCancelled else { return }
        let matches = try? await ServiceSearchResults.loadMatches(link, query: query)
        guard !Task.isCancelled else { return }
        if let matches { results.add(matches, from: link) }
        else { results.reconcile(link, versions: nil) }
        if let pending { self.pending = pending - 1 }

        // Each source publishes once, then only removes results as visibility changes.
        while !Task.isCancelled {
            do { try await waitForRecheck() } catch { return }
            guard !Task.isCancelled else { return }
            let ids = results.ids(for: link)
            guard !ids.isEmpty else { return }
            let versions = try? await ServiceSearchResults.visibleVersions(ids, on: link)
            guard !Task.isCancelled else { return }
            results.reconcile(link, versions: versions)
            if let opening, !results.contains(opening.hit) {
                close()
                readError = "正文已变化或无法访问，请重新搜索。"
            }
        }
    }
}
