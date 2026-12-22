import Foundation
import SwiftUI

struct PublicationHistoryView: View {
    enum Start { case mine, plaza, recommend }

    let workspace: Workspace
    let title: String
    var initialService: UUID? = nil
    var start: Start = .mine
    @Environment(ReaderPreferences.self) private var prefs
    @Environment(\.dismiss) private var dismiss
    @State private var selectedService: UUID?

    private var link: ServiceLink? {
        workspace.services.first { $0.connectionSession == (selectedService ?? initialService) }
            ?? workspace.services.first { $0.info.canPublish }
            ?? workspace.services.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("返回") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("public.sheet.back")
            }
            Text(start == .mine ? "本人历史包含当前 Cloud 服务的发布记录，以及已迁移的 Spark 1.0 历史快照。快照仅本人可见。"
                 : "公开后，这台 Cloud 的所有成员都能看到正文和公开昵称。")
                .font(.callout)
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            if let link {
                if workspace.services.count > 1 {
                    Picker("来源服务", selection: Binding(
                        get: { self.link?.connectionSession },
                        set: { selectedService = $0 }
                    )) {
                        ForEach(workspace.services, id: \.connectionSession) { service in
                            Text(verbatim: service.label).tag(Optional(service.connectionSession))
                        }
                    }
                    .accessibilityIdentifier("public.history.service")
                }
                PublicationServiceHistory(link: link, start: start) {
                    self.link?.connectionSession == link.connectionSession
                }
                .id(link.connectionSession)
            } else {
                Text(workspace.isLocal ? "尚未连接服务" : "内置示例 · 无真实发布记录")
                    .font(.headline)
                    .accessibilityIdentifier("public.history.unconnected")
                Text("连接 Cloud 后，可浏览公共广场和管理自己的发布记录。")
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
        }
        .padding(20)
        .frame(minWidth: 340, idealWidth: 500, maxWidth: 660, minHeight: 300, idealHeight: 510)
        .background(Theme.paper)
        .foregroundStyle(Theme.ink)
        .tint(prefs.control)
    }
}

struct PublicationDraft {
    enum Kind: String, CaseIterable, Identifiable {
        case annotation, clip

        var id: Self { self }
        var title: String { self == .annotation ? "批注" : "剪藏" }

        static func label(for value: String) -> String {
            Self(rawValue: value)?.title ?? "公开内容"
        }

        static func label(for record: PublicationRecord) -> String {
            switch record.legacyKind {
            case "note": "旧版公开批注"
            case "reflection": "旧版读后感"
            case "recommendation": "旧版广场推荐"
            default: record.isLegacy ? "旧版" + label(for: record.kind) : label(for: record.kind)
            }
        }
    }

    struct Preview {
        let request = UUID().uuidString
        let kind: Kind
        let title: String
        let text: String
        let nickname: String
        let url: String
        let source: PublicationSource?
    }

    var kind: Kind = .annotation
    var title = ""
    var text = ""
    var nickname = ""
    var url = ""
    /// The private version that the public copy came from. The service checks it when publishing.
    var source: PublicationSource?
    var confirmsRights = false

    private var address: String { url.trimmingCharacters(in: .whitespacesAndNewlines) }
    var invalidURL: Bool { !address.isEmpty && PublicLink(address) == nil }

    var invalidFields: Bool {
        !Self.valid(title, limit: 256) || !Self.valid(text, limit: 50_000, multiline: true)
            || !Self.valid(nickname, limit: 64)
    }

    var canPreview: Bool {
        confirmsRights && !invalidFields && !invalidURL
    }

    func preview() -> Preview? {
        guard canPreview else { return nil }
        return Preview(kind: kind, title: title, text: text, nickname: nickname,
                       url: address, source: source)
    }

    private static func valid(_ value: String, limit: Int, multiline: Bool = false) -> Bool {
        let scalars = value.unicodeScalars
        guard scalars.count <= limit, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        return scalars.allSatisfy {
            switch $0.value {
            case 9, 10, 13: multiline
            case 0...8, 11, 12, 14...31, 127...159: false
            case 0x2028, 0x2029: multiline
            default: true
            }
        }
    }
}

struct PublicationHistoryState {
    private(set) var items: [PublicationRecord] = []
    private(set) var next: Int?
    private(set) var loaded = false
    private(set) var operation: UUID?
    private var confirmedWithdrawals: Set<String> = []

    mutating func begin() -> UUID? {
        guard operation == nil else { return nil }
        let id = UUID()
        operation = id
        return id
    }

    func accepts(_ id: UUID) -> Bool { operation == id }

    mutating func finish(_ id: UUID) {
        if accepts(id) { operation = nil }
    }

    mutating func reset() { self = Self() }

    mutating func apply(_ page: PublicationPage, before: Int?, operation: UUID) {
        guard accepts(operation) else { return }
        if before == nil { items = [] }
        var seen = Set(items.map(\.id))
        items.append(contentsOf: page.items.filter { seen.insert($0.id).inserted })
        next = page.next
        loaded = true
    }

    mutating func markWithdrawn(_ id: String, operation: UUID) {
        guard accepts(operation) else { return }
        confirmedWithdrawals.insert(id)
    }

    func isWithdrawn(_ item: PublicationRecord) -> Bool {
        item.withdrawn != 0 || confirmedWithdrawals.contains(item.id)
    }

    func canWithdraw(_ item: PublicationRecord) -> Bool {
        item.seq > 0 && !isWithdrawn(item)
    }
}

private struct PublicationServiceHistory: View {
    private enum Scope: String {
        case mine, plaza, hidden
    }

    let link: ServiceLink
    let start: PublicationHistoryView.Start
    let isCurrentService: @MainActor () -> Bool
    @State private var scope: Scope = .mine
    @State private var history = PublicationHistoryState()
    @State private var pending: Task<Void, Never>?
    @State private var failure: String?
    @State private var notice: String?
    @State private var withdrawal: PublicationRecord?
    @State private var showingWithdrawal = false
    @State private var takedown: PublicationRecord?
    @State private var showingTakedown = false
    @State private var composer = PublicationComposer()
    @State private var query = ""

    private var busy: Bool { history.operation != nil }
    private var recommends: Bool { link.info.canUsePublicSources }
    private var manages: Bool { link.info.canManagePublicSources }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: (link.info.canPublish ? "真实发布记录 · " : "来源服务 · ") + link.label)
                .font(.callout).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("public.history.source")
            if link.info.canPublish {
                if composer.isOpen {
                    Button(composer.attempted ? "返回记录" : "取消发布") {
                        // Keep the reminder to check the record when the last result is unknown.
                        if !composer.attempted { failure = nil }
                        closeComposer()
                        if !history.loaded { load() }
                    }
                        .disabled(busy)
                } else {
                    Picker("查看范围", selection: Binding(get: { scope }, set: switchScope)) {
                        Text("本人历史").tag(Scope.mine)
                        Text("公共广场").tag(Scope.plaza)
                        if manages { Text("已下架").tag(Scope.hidden) }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("public.history.scope")
                    toolbar
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if let notice { Text(notice).foregroundStyle(Theme.muted) }
                        if let failure {
                            Label(failure, systemImage: "exclamationmark.circle")
                                .accessibilityIdentifier("public.history.failure")
                        }
                        if busy {
                            ProgressView("正在处理…").controlSize(.small)
                        }
                        if composer.step == .choosing {
                            chooser
                        } else if composer.isOpen {
                            editor
                        } else {
                            records
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .id(composer.preview?.request ?? (composer.isOpen ? "draft" : scope.rawValue))
            } else {
                Text("当前服务或身份无法查询、发布或撤回公开内容。")
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
        }
        .onAppear {
            guard !history.loaded, !busy else { return }
            scope = start == .plaza ? .plaza : .mine
            if start == .recommend && recommends { recommend() } else { load() }
        }
        .onDisappear {
            resetHistory()
            scope = .mine
        }
        .alert("确认撤回这条公开内容？", isPresented: $showingWithdrawal, presenting: withdrawal) { item in
            Button("取消", role: .cancel) { withdrawal = nil }
            Button("确认撤回", role: .destructive) {
                withdraw(item)
                withdrawal = nil
            }
        } message: { item in
            Text(verbatim: "「\(item.title)」将从 \(link.name) 的公开内容中撤回。")
        }
        .alert(scope == .hidden ? "恢复显示这条内容？" : "下架这条内容？", isPresented: $showingTakedown,
               presenting: takedown) { item in
            Button("取消", role: .cancel) { takedown = nil }
            if scope == .hidden {
                Button("确认恢复") { hide(item, false) }
            } else {
                Button("确认下架", role: .destructive) { hide(item, true) }
            }
        } message: { item in
            Text(verbatim: "「\(item.title)」" + (scope == .hidden
                ? "会重新出现在广场，作者已撤回的除外。" : "不再出现在广场，作者会在自己的记录里看到下架状态。"))
        }
    }

    private var toolbar: some View {
        ViewThatFits(in: .horizontal) {
            HStack { toolbarButtons }.fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading) { toolbarButtons }
        }
    }

    @ViewBuilder private var toolbarButtons: some View {
        Button("刷新", systemImage: "arrow.clockwise") { load() }
            .accessibilityIdentifier("public.history.refresh")
            .disabled(busy)
        if scope == .mine {
            if recommends {
                Button("推荐我的剪藏", systemImage: "doc.text") { recommend() }
                    .accessibilityIdentifier("public.history.recommend")
                    .disabled(busy)
            }
            Button("发布一条内容", systemImage: "square.and.pencil") {
                notice = nil
                failure = nil
                composer.write()
            }
            .accessibilityIdentifier("public.history.compose")
            .disabled(busy || !link.info.canPublish)
        }
    }

    @ViewBuilder private var records: some View {
        if history.loaded && history.items.isEmpty && !busy && failure == nil {
            Text(scope == .mine ? "此服务暂无你的发布历史。" : (scope == .plaza ? "公共广场暂无公开内容。" : "没有已下架的内容。"))
                .foregroundStyle(Theme.muted)
                .accessibilityIdentifier("public.history.empty")
        }
        ForEach(history.items) { item in
            VStack(alignment: .leading, spacing: 10) {
                Text(verbatim: item.title).font(.headline)
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: PublicationDraft.Kind.label(for: item) + " · " + item.nickname)
                    Text("发布于 \(date(item.created))")
                    if history.isWithdrawn(item) {
                        Text(item.withdrawn == 0 ? "已撤回" : "已撤回 · \(date(item.withdrawn))")
                    }
                    if item.hidden { Label("已被管理员下架", systemImage: "eye.slash") }
                    if item.isLegacy {
                        Label("Spark 1.0 历史快照 · 仅本人可见", systemImage: "lock")
                    }
                }
                .font(.callout)
                .foregroundStyle(Theme.muted)
                Text(verbatim: item.text)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if let url = item.link { Link("查看原文 ↗", destination: url).help(url.absoluteString) }
                if item.isLegacy && !history.isWithdrawn(item) {
                    Text("如需撤回，请在 Spark 1.0 原服务处理。")
                        .font(.callout)
                        .foregroundStyle(Theme.muted)
                } else if scope == .mine && history.canWithdraw(item) {
                    Button("撤回…") {
                        withdrawal = item
                        showingWithdrawal = true
                    }
                    .disabled(busy)
                    .accessibilityIdentifier("public.history.withdraw." + item.id)
                } else if scope != .mine && manages {
                    Button(scope == .hidden ? "恢复显示…" : "下架…") {
                        takedown = item
                        showingTakedown = true
                    }
                    .disabled(busy)
                    .accessibilityIdentifier("public.history.takedown." + item.id)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(Theme.sidebar, in: .rect(cornerRadius: 8))
            .accessibilityIdentifier("public.history.record." + item.id)
        }
        if let before = history.next {
            Button("加载更多") { load(before: before) }
                .disabled(busy)
                .accessibilityIdentifier("public.history.more")
        }
    }

    private var chooser: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("选择要推荐的剪藏").font(.headline).accessibilityAddTraits(.isHeader)
            Text("只列出你在这台 Cloud 上的文稿。本机剪藏需先发送到这台 Cloud。选择后先生成公开副本供核对，此时不会发布。")
                .font(.callout).foregroundStyle(Theme.muted)
            HStack {
                TextField("搜索文稿", text: $query).textFieldStyle(.roundedBorder).onSubmit { findClips() }
                Button("搜索") { findClips() }
            }
            .disabled(busy)
            if let choices = composer.choices {
                if choices.isEmpty { Text("没有匹配的文稿。").foregroundStyle(Theme.muted) }
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(choices.prefix(100)) { document in
                        HStack {
                            Text(verbatim: document.title).frame(maxWidth: .infinity, alignment: .leading)
                            Button("选择") { prepare(document) }
                                .disabled(busy)
                                .accessibilityLabel(Text(verbatim: "选择 " + document.title))
                                .publicSceneIdentifier("public.recommend.choose." + document.id, label: document.title)
                        }
                        .padding(.vertical, 8)
                        Divider()
                    }
                }
                if choices.count > 100 {
                    Text("只显示前 100 篇，请用搜索缩小范围。").font(.callout).foregroundStyle(Theme.muted)
                }
            }
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let preview = composer.preview {
                Text("发布预览").font(.headline).accessibilityAddTraits(.isHeader)
                Text(verbatim: recommends ? "受众 · 这台 Cloud 的所有成员" : "受众 · " + link.name + " 的公共服务读者")
                Text(verbatim: "发布至 · " + link.label).foregroundStyle(Theme.muted)
                Text(verbatim: preview.kind.title + " · 公开昵称 " + preview.nickname)
                if recommends { Text("不含图片和附件").foregroundStyle(Theme.muted) }
                if !preview.url.isEmpty { Text(verbatim: "原文 · " + preview.url).textSelection(.enabled) }
                Text(verbatim: preview.title).font(.headline)
                Text(verbatim: preview.text)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Text("已确认拥有公开这些内容的权利。").font(.callout).foregroundStyle(Theme.muted)
                Button(composer.attempted ? "再次确认公开发布" : "确认公开发布") { publish() }
                    .buttonStyle(.borderedProminent)
                    .disabled(busy || !link.info.canPublish)
                    .publicSceneIdentifier("public.history.confirmPublish", label: "确认公开发布")
                if !composer.attempted {
                    Button("返回编辑") { composer.edit() }
                }
            } else {
                Text(composer.copy == nil ? "手工发布一条内容" : "推荐剪藏到广场")
                    .font(.headline).accessibilityAddTraits(.isHeader)
                if let copy = composer.copy {
                    Text("已去掉 \(copy.notes) 处私人批注或划线标记，\(copy.images) 张图片不随正文公开。请通读正文，确认没有其他私人内容。")
                        .accessibilityIdentifier("public.recommend.removed")
                    if copy.localPaths {
                        Label("正文里有像本机文件路径的文字，请检查后再公开。", systemImage: "exclamationmark.triangle")
                    }
                    Button("重新选择文稿") { recommend() }.disabled(busy)
                } else {
                    Picker("类型", selection: $composer.draft.kind) {
                        ForEach(PublicationDraft.Kind.allCases) { kind in
                            Text(kind.title).tag(kind)
                        }
                    }
                }
                TextField("标题", text: $composer.draft.title).textFieldStyle(.roundedBorder)
                TextField("公开昵称", text: $composer.draft.nickname).textFieldStyle(.roundedBorder)
                if recommends {
                    TextField("原文链接（可不填）", text: $composer.draft.url).textFieldStyle(.roundedBorder)
                    if composer.draft.invalidURL {
                        Text("原文链接需以 https:// 开头，且不含空格和 # 号，也可以留空。")
                            .font(.callout).foregroundStyle(Theme.muted)
                    }
                }
                Text("正文").font(.callout)
                TextEditor(text: $composer.draft.text)
                    .frame(minHeight: composer.copy == nil ? 100 : 220)
                    .scrollContentBackground(.hidden)
                    .padding(4)
                    .background(Theme.sidebar, in: .rect(cornerRadius: 6))
                    .accessibilityLabel("正文")
                Toggle("我拥有公开发布这段内容的权利", isOn: $composer.draft.confirmsRights)
                    .publicSceneIdentifier("public.history.rights", label: "我拥有公开发布这段内容的权利")
                if composer.draft.confirmsRights && composer.draft.invalidFields {
                    Text("请填写三项内容。标题最多 256 字，公开昵称最多 64 字，正文最多 50,000 字。标题和昵称需为单行。")
                        .font(.callout).foregroundStyle(Theme.muted)
                }
                Button("预览内容与受众") {
                    failure = nil
                    composer.showPreview()
                }
                    .disabled(!composer.draft.canPreview || !link.info.canPublish)
                    .publicSceneIdentifier("public.history.preview", label: "预览内容与受众")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func date(_ seconds: Int) -> String {
        Date(timeIntervalSince1970: TimeInterval(seconds)).formatted(
            .dateTime.year().month().day().hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)
                .locale(Locale(identifier: "zh_CN"))
        )
    }

    private func closeComposer() {
        composer.close()
        query = ""
    }

    private func recommend() {
        guard recommends, !busy else { return }
        notice = nil
        query = ""
        composer.choose()
        findClips()
    }

    private func findClips() {
        run { operation in
            do { try await composer.search(query, on: link) }
            catch {
                guard accepts(operation) else { return }
                failure = "读取文稿清单失败，请重试。"
            }
        }
    }

    private func prepare(_ document: ServiceConnection.Document) {
        run { operation in
            do { try await composer.prepare(document.id, on: link) }
            catch {
                guard accepts(operation) else { return }
                failure = PublicationComposer.prepareFailure(error)
            }
        }
    }

    private func resetHistory() {
        pending?.cancel()
        pending = nil
        history.reset()
        closeComposer()
        failure = nil
        notice = nil
        showingWithdrawal = false
        withdrawal = nil
        showingTakedown = false
        takedown = nil
    }

    private func switchScope(_ newScope: Scope) {
        guard scope != newScope else { return }
        resetHistory()
        scope = newScope
        load()
    }

    private func load(before: Int? = nil) {
        let requestedScope = scope
        run { operation in await read(requestedScope, before: before, operation: operation) }
    }

    private func read(_ requestedScope: Scope, before: Int?, operation: UUID) async {
        do {
            let page: PublicationPage
            switch requestedScope {
            case .mine: page = try await link.api.publicationHistory(before: before)
            case .plaza: page = try await link.api.publicationList(before: before)
            case .hidden: page = try await link.api.publicationList(before: before, hidden: true)
            }
            guard accepts(operation) else { return }
            history.apply(page, before: before, operation: operation)
        } catch {
            guard accepts(operation) else { return }
            if before != nil {
                failure = "加载更多失败，请重试。"
            } else {
                failure = requestedScope == .mine ? "读取发布历史失败，请刷新重试。" : "读取公共广场失败，请刷新重试。"
            }
        }
    }

    private func withdraw(_ item: PublicationRecord) {
        guard scope == .mine, let current = history.items.first(where: { $0.id == item.id }),
              history.canWithdraw(current) else { return }
        notice = nil
        run { operation in
            do {
                try await link.api.withdrawPublication(id: item.id)
                guard accepts(operation) else { return }
                history.markWithdrawn(item.id, operation: operation)
            } catch {
                guard accepts(operation) else { return }
                failure = "未能确认撤回结果。请刷新记录核对状态。"
            }
        }
    }

    private func hide(_ item: PublicationRecord, _ hidden: Bool) {
        takedown = nil
        let current = scope
        guard manages, current == (hidden ? .plaza : .hidden),
              history.items.contains(where: { $0.id == item.id }) else { return }
        notice = nil
        run { operation in
            do {
                try await link.api.hidePublication(id: item.id, hidden: hidden)
                guard accepts(operation) else { return }
                notice = hidden ? "已下架。" : "已恢复显示。"
                await read(current, before: nil, operation: operation)
            } catch {
                guard accepts(operation) else { return }
                failure = "未能确认处理结果。请刷新记录核对状态。"
            }
        }
    }

    private func publish() {
        guard scope == .mine, link.info.canPublish, composer.step == .preview else { return }
        run { operation in
            let outcome = await composer.publish(on: link)
            guard accepts(operation) else { return }
            switch outcome {
            case .published:
                notice = "已公开发布。"
                await read(.mine, before: nil, operation: operation)
            case .refused(let message): failure = message
            case .unknown: failure = "未能确认发布结果。可按原内容再次确认，或返回记录刷新核对。"
            case .discarded: break
            }
        }
    }

    private func run(_ action: @escaping @MainActor (UUID) async -> Void) {
        guard link.info.canPublish, isCurrentService(), let operation = history.begin() else { return }
        failure = nil
        pending = Task { @MainActor in
            guard accepts(operation) else { return }
            await action(operation)
            guard accepts(operation) else { return }
            history.finish(operation)
            pending = nil
        }
    }

    private func accepts(_ operation: UUID) -> Bool {
        !Task.isCancelled && isCurrentService() && history.accepts(operation)
    }
}
