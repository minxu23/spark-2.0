import Foundation
import SwiftUI

struct PublicationHistoryView: View {
    let workspace: Workspace
    let title: String
    @Environment(ReaderPreferences.self) private var prefs
    @Environment(\.dismiss) private var dismiss
    @State private var selectedService: UUID?

    private var link: ServiceLink? {
        workspace.services.first { $0.connectionSession == selectedService }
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
            Text("本人历史包含当前 Cloud 服务的发布记录，以及已迁移的 Spark 1.0 历史快照。快照仅本人可见。")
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
                PublicationServiceHistory(link: link) {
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
    }

    var kind: Kind = .annotation
    var title = ""
    var text = ""
    var nickname = ""
    var confirmsRights = false

    var invalidFields: Bool {
        !Self.valid(title, limit: 256) || !Self.valid(text, limit: 50_000, multiline: true)
            || !Self.valid(nickname, limit: 64)
    }

    var canPreview: Bool {
        confirmsRights && !invalidFields
    }

    func preview() -> Preview? {
        guard canPreview else { return nil }
        return Preview(kind: kind, title: title, text: text, nickname: nickname)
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
        case mine, plaza
    }

    let link: ServiceLink
    let isCurrentService: @MainActor () -> Bool
    @State private var scope: Scope = .mine
    @State private var history = PublicationHistoryState()
    @State private var pending: Task<Void, Never>?
    @State private var failure: String?
    @State private var notice: String?
    @State private var withdrawal: PublicationRecord?
    @State private var showingWithdrawal = false
    @State private var showingComposer = false
    @State private var draft = PublicationDraft()
    @State private var preview: PublicationDraft.Preview?
    @State private var attemptedPublish = false

    private var busy: Bool { history.operation != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: (link.info.canPublish ? "真实发布记录 · " : "来源服务 · ") + link.label)
                .font(.callout).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("public.history.source")
            if link.info.canPublish {
                if showingComposer {
                    Button(attemptedPublish ? "返回记录" : "取消发布") { closeComposer() }
                        .disabled(busy)
                } else {
                    Picker("查看范围", selection: Binding(get: { scope }, set: switchScope)) {
                        Text("本人历史").tag(Scope.mine)
                        Text("公共广场").tag(Scope.plaza)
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
                        if showingComposer {
                            composer
                        } else {
                            records
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .id(preview?.request ?? (showingComposer ? "draft" : scope.rawValue))
            } else {
                Text("当前服务或身份无法查询、发布或撤回公开内容。")
                    .foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
        }
        .onAppear { if !history.loaded { load() } }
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
            Button("发布一条内容", systemImage: "square.and.pencil") {
                notice = nil
                failure = nil
                showingComposer = true
            }
            .accessibilityIdentifier("public.history.compose")
            .disabled(busy || !link.info.canPublish)
        }
    }

    @ViewBuilder private var records: some View {
        if history.loaded && history.items.isEmpty && !busy && failure == nil {
            Text(scope == .mine ? "此服务暂无你的发布历史。" : "公共广场暂无公开内容。")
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
                    if item.isLegacy {
                        Label("Spark 1.0 历史快照 · 仅本人可见", systemImage: "lock")
                    }
                }
                .font(.callout)
                .foregroundStyle(Theme.muted)
                Text(verbatim: item.text)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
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

    private var composer: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let preview {
                Text("发布预览").font(.headline).accessibilityAddTraits(.isHeader)
                Text(verbatim: "受众 · " + link.name + " 的公共服务读者")
                Text(verbatim: "发布至 · " + link.label).foregroundStyle(Theme.muted)
                Text(verbatim: preview.kind.title + " · 公开昵称 " + preview.nickname)
                Text(verbatim: preview.title).font(.headline)
                Text(verbatim: preview.text)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Text("已确认拥有公开这些内容的权利。").font(.callout).foregroundStyle(Theme.muted)
                Button(attemptedPublish ? "再次确认公开发布" : "确认公开发布") { publish(preview) }
                    .buttonStyle(.borderedProminent)
                    .disabled(busy || !link.info.canPublish)
                    .accessibilityIdentifier("public.history.confirmPublish")
                if !attemptedPublish {
                    Button("返回编辑") { self.preview = nil }
                }
            } else {
                Text("手工发布一条内容").font(.headline).accessibilityAddTraits(.isHeader)
                Picker("类型", selection: $draft.kind) {
                    ForEach(PublicationDraft.Kind.allCases) { kind in
                        Text(kind.title).tag(kind)
                    }
                }
                TextField("标题", text: $draft.title).textFieldStyle(.roundedBorder)
                TextField("公开昵称", text: $draft.nickname).textFieldStyle(.roundedBorder)
                Text("正文").font(.callout)
                TextEditor(text: $draft.text)
                    .frame(minHeight: 100)
                    .scrollContentBackground(.hidden)
                    .padding(4)
                    .background(Theme.sidebar, in: .rect(cornerRadius: 6))
                    .accessibilityLabel("正文")
                Toggle("我拥有公开发布这段内容的权利", isOn: $draft.confirmsRights)
                if draft.confirmsRights && draft.invalidFields {
                    Text("请填写三项内容。标题最多 256 字，公开昵称最多 64 字，正文最多 50,000 字。标题和昵称需为单行。")
                        .font(.callout).foregroundStyle(Theme.muted)
                }
                Button("预览内容与受众") { preview = draft.preview() }
                    .disabled(!draft.canPreview || !link.info.canPublish)
                    .accessibilityIdentifier("public.history.preview")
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
        showingComposer = false
        draft = PublicationDraft()
        preview = nil
        attemptedPublish = false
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

    private func publish(_ preview: PublicationDraft.Preview) {
        guard scope == .mine, link.info.canPublish, showingComposer,
              self.preview?.request == preview.request else { return }
        run { operation in
            attemptedPublish = true
            do {
                try await link.api.publish(request: preview.request, kind: preview.kind.rawValue,
                                           title: preview.title, text: preview.text, nickname: preview.nickname)
                guard accepts(operation) else { return }
                closeComposer()
                notice = "已公开发布。"
                await read(.mine, before: nil, operation: operation)
            } catch {
                guard accepts(operation) else { return }
                failure = "未能确认发布结果。可按原内容再次确认，或返回记录刷新核对。"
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
