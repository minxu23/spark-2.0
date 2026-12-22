import Foundation
import Observation

/// The shared catalogue of one Cloud. It holds feed metadata only. Following stays private to the member.
struct PublicDirectory: Decodable, Sendable {
    struct Source: Decodable, Identifiable, Sendable, Equatable {
        let id, name, kind, url, about, error: String
        let revision, checked: Int
        let active, followed: Bool
    }
    struct Suggestion: Decodable, Identifiable, Sendable, Equatable {
        let id, name, kind, url, note, state: String
        let created: Int
    }
    struct Item: Decodable, Identifiable, Sendable, Equatable {
        let id, source, sourceName, kind, title, url, document, job: String
        let at: Int
        var waiting: Bool
    }
    struct Page: Decodable, Sendable {
        let items: [Item]
        /// Opaque. Send it back unchanged.
        let next: String?
    }

    let sources: [Source]
    let suggestions: [Suggestion]
    /// Present only for the owner.
    let review: [Suggestion]?

    var followed: [Source] { sources.filter(\.followed) }
    var others: [Source] { sources.filter { !$0.followed && $0.active } }

    static func kindName(_ kind: String) -> String { kind == "podcast" ? "播客" : "信息" }
}

/// One dialog's input. It survives a rejected value and is discarded with the session.
struct PublicSourceForm: Identifiable, Equatable, Sendable {
    enum Mode: Equatable, Sendable {
        case suggest, add
        case edit(id: String, revision: Int)
    }

    let id = UUID()
    let mode: Mode
    var name = ""
    var kind = "info"
    var url = ""
    var about = ""
    var note = ""
    var confirmed = false

    static func editing(_ source: PublicDirectory.Source) -> Self {
        Self(mode: .edit(id: source.id, revision: source.revision), name: source.name, kind: source.kind,
             url: source.url, about: source.about)
    }

    var asksAddress: Bool { mode == .suggest || mode == .add }

    var problem: String? {
        guard Self.line(name, limit: 128, optional: false) else { return "请填写名称，最多 128 字，不能换行。" }
        if asksAddress && PublicLink(trimmed(url)) == nil {
            return "订阅地址需以 https:// 开头，且不含空格和 # 号。"
        }
        if mode == .suggest {
            guard Self.line(note, limit: 500, optional: true) else { return "说明最多 500 字，不能换行。" }
            return confirmed ? nil : "请先确认提交范围。"
        }
        return Self.line(about, limit: 300, optional: true) ? nil : "简介最多 300 字，不能换行。"
    }

    var request: (operation: String, payload: [String: Any])? {
        guard problem == nil else { return nil }
        switch mode {
        case .suggest:
            return ("public_suggest", ["name": trimmed(name), "kind": kind, "url": trimmed(url),
                                       "note": trimmed(note), "confirm": true])
        case .add:
            return ("public_source_save", ["name": trimmed(name), "kind": kind, "url": trimmed(url),
                                           "about": trimmed(about)])
        case .edit(let id, let revision):
            return ("public_source_save", ["id": id, "revision": revision, "name": trimmed(name),
                                           "about": trimmed(about)])
        }
    }

    private func trimmed(_ value: String) -> String { value.trimmingCharacters(in: .whitespacesAndNewlines) }

    private static func line(_ value: String, limit: Int, optional: Bool) -> Bool {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return (optional || !text.isEmpty) && text.unicodeScalars.count <= limit
            && !text.unicodeScalars.contains {
                CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0)
            }
    }
}

extension ServiceConnection {
    func publicDirectory() async throws -> PublicDirectory { try await call("public_sources") }

    func publicLatest(source: String = "", after: String? = nil) async throws -> PublicDirectory.Page {
        var payload: [String: Any] = [:]
        if !source.isEmpty { payload["source"] = source }
        if let after { payload["after"] = after }
        let page: PublicDirectory.Page = try await call("public_latest", payload)
        // A repeated cursor would load the same page forever.
        guard page.next == nil || (page.next != after && !page.items.isEmpty) else { throw Failure(code: 0) }
        return page
    }

    func followPublicSource(_ id: String, _ follow: Bool) async throws {
        struct Receipt: Decodable { let id: String; let followed: Bool }
        let receipt: Receipt = try await call("public_follow", ["id": id, "follow": follow])
        guard receipt.id == id, receipt.followed == follow else { throw Failure(code: 0) }
    }

    /// Queues the item in the member's private inbox. Collection still needs a confirmed subscription plan.
    func collectPublicItem(_ item: PublicDirectory.Item) async throws {
        struct Receipt: Decodable { let item: String }
        let receipt: Receipt = try await call("public_collect", ["source": item.source, "id": item.id])
        guard !receipt.item.isEmpty else { throw Failure(code: 0) }
    }

    /// Returns true when a suggested address is already in the directory.
    func submitPublicSource(_ form: PublicSourceForm) async throws -> Bool {
        struct Receipt: Decodable { let id, listed: String? }
        guard let request = form.request else { throw Failure(code: 400) }
        let receipt: Receipt = try await call(request.operation, request.payload)
        guard receipt.id != nil || (form.mode == .suggest && receipt.listed != nil) else { throw Failure(code: 0) }
        return receipt.listed != nil
    }

    func reviewPublicSuggestion(_ id: String, accept: Bool) async throws {
        try await managePublicSource("public_review", id, ["accept": accept])
    }

    func removePublicSource(_ id: String, revision: Int) async throws {
        try await managePublicSource("public_source_remove", id, ["revision": revision])
    }

    func checkPublicSource(_ id: String) async throws {
        try await managePublicSource("public_source_check", id)
    }

    private func managePublicSource(_ operation: String, _ id: String, _ fields: [String: Any] = [:]) async throws {
        struct Receipt: Decodable { let id: String }
        let receipt: Receipt = try await call(operation, fields.merging(["id": id]) { _, new in new })
        guard receipt.id == id else { throw Failure(code: 0) }
    }
}

@MainActor @Observable
final class PublicDirectoryModel {
    typealias Source = PublicDirectory.Source
    typealias Item = PublicDirectory.Item

    private(set) var directory: PublicDirectory?
    private(set) var items: [Item] = []
    private(set) var next: String?
    /// The inspected source, or empty for everything the member follows.
    private(set) var filter = ""
    private(set) var canManage = false
    private(set) var busy = false
    private(set) var notice = ""
    private(set) var formError = ""
    private(set) var opened: ServiceConnection.Document?
    var form: PublicSourceForm? { didSet { if form?.id != oldValue?.id { formError = "" } } }
    private var work: Task<Void, Never>?
    private var generation = UUID()

    func reset() {
        generation = UUID()
        work?.cancel()
        work = nil
        busy = false
        directory = nil
        items = []
        next = nil
        filter = ""
        canManage = false
        form = nil
        opened = nil
        notice = ""
    }

    func closeDocument() { opened = nil }

    func reload(_ link: ServiceLink) {
        run(link) { try await self.read(link, filter: self.filter, stamp: $0) }
    }

    func show(_ source: String, on link: ServiceLink) {
        run(link) { try await self.read(link, filter: source, stamp: $0) }
    }

    func more(_ link: ServiceLink) {
        guard let after = next else { return }
        let source = filter
        run(link) { stamp in
            let page = try await self.accept(stamp) { try await link.api.publicLatest(source: source, after: after) }
            self.append(page)
        }
    }

    func follow(_ source: Source, _ follow: Bool, on link: ServiceLink) {
        change(link, done: follow ? "已关注。新内容不会自动抓取。" : "已取消关注。已收录的文章和笔记保留。") {
            try await link.api.followPublicSource(source.id, follow)
        }
    }

    func collect(_ item: Item, on link: ServiceLink) {
        run(link) { stamp in
            try await self.accept(stamp) { try await link.api.collectPublicItem(item) }
            if let index = self.items.firstIndex(where: { $0.id == item.id }) { self.items[index].waiting = true }
            self.notice = "已加入待处理。预览并确认计划后才会抓取。"
        }
    }

    func open(_ item: Item, on link: ServiceLink) {
        guard !item.document.isEmpty else { return }
        run(link) { stamp in
            self.opened = try await self.accept(stamp) { try await link.api.read(item.document) }
        }
    }

    func submit(_ link: ServiceLink) {
        guard let form else { return }
        if let problem = form.problem {
            formError = problem
            return
        }
        guard form.mode == .suggest || canManage else { return }
        formError = ""
        run(link, submitting: form.id) { stamp in
            let listed = try await self.accept(stamp) { try await link.api.submitPublicSource(form) }
            if self.form?.id == form.id { self.form = nil }
            let message = switch form.mode {
            case .suggest: !listed ? "已提交给管理员。" : "目录里已有这个来源，可以直接关注。"
            case .add: "已加入目录，稍后开始检查。"
            case .edit: "已保存。"
            }
            try await self.refresh(link, stamp: stamp, after: message)
        }
    }

    func review(_ entry: PublicDirectory.Suggestion, accept: Bool, on link: ServiceLink) {
        guard canManage else { return }
        change(link, done: accept ? "已加入目录。" : "已标记为不采纳。") {
            try await link.api.reviewPublicSuggestion(entry.id, accept: accept)
        }
    }

    func remove(_ source: Source, on link: ServiceLink) {
        guard canManage else { return }
        change(link, done: "已移除。") { try await link.api.removePublicSource(source.id, revision: source.revision) }
    }

    func check(_ source: Source, on link: ServiceLink) {
        guard canManage else { return }
        change(link, done: "已安排检查，请稍后刷新。") { try await link.api.checkPublicSource(source.id) }
    }

    private func change(_ link: ServiceLink, done: String, _ action: @escaping @MainActor () async throws -> Void) {
        run(link) { stamp in
            try await self.accept(stamp, action)
            try await self.refresh(link, stamp: stamp, after: done)
        }
    }

    /// The change is already saved. A failed refresh must not read as a failed change.
    private func refresh(_ link: ServiceLink, stamp: UUID, after message: String) async throws {
        do {
            try await read(link, filter: filter, stamp: stamp)
            notice = message
        } catch {
            guard stamp == generation else { throw error }
            if [401, 403].contains((error as? ServiceConnection.Failure)?.code) { throw error }
            notice = message + "目录未能更新，请刷新。"
        }
    }

    private func read(_ link: ServiceLink, filter requested: String, stamp: UUID) async throws {
        let fresh = try await accept(stamp) { try await link.api.publicDirectory() }
        // A removed source cannot be inspected any more.
        let source = fresh.sources.contains { $0.id == requested && $0.active } ? requested : ""
        let page = try await accept(stamp) { try await link.api.publicLatest(source: source) }
        directory = fresh
        filter = source
        items = []
        append(page)
    }

    private func append(_ page: PublicDirectory.Page) {
        var seen = Set(items.map(\.id))
        items += page.items.filter { seen.insert($0.id).inserted }
        next = page.next
    }

    /// Discards a reply that arrives after a service or identity switch, even when the request ignored cancellation.
    private func accept<T>(_ stamp: UUID, _ request: @MainActor () async throws -> T) async throws -> T {
        let value = try await request()
        guard stamp == generation else { throw CancellationError() }
        return value
    }

    private func verify(_ link: ServiceLink, stamp: UUID) async throws {
        let info = try await accept(stamp) { try await link.api.capabilities() }
        guard info.canUsePublicSources, info.workspace.utf8.elementsEqual(link.info.workspace.utf8),
              info.member.utf8.elementsEqual(link.info.member.utf8) else {
            throw ServiceConnection.Failure(code: 403)
        }
        canManage = info.canManagePublicSources
    }

    private func run(_ link: ServiceLink, submitting formID: UUID? = nil,
                     _ action: @escaping @MainActor (UUID) async throws -> Void) {
        guard !busy, link.info.canUsePublicSources else { return }
        busy = true
        notice = ""
        let stamp = generation
        work = Task {
            defer {
                if stamp == generation {
                    busy = false
                    work = nil
                }
            }
            do {
                try Task.checkCancellation()
                try await verify(link, stamp: stamp)
                try await action(stamp)
            } catch {
                guard stamp == generation else { return }
                await recover(error, link: link, stamp: stamp, formID: formID)
            }
        }
    }

    private func recover(_ error: Error, link: ServiceLink, stamp: UUID, formID: UUID?) async {
        let failure = error as? ServiceConnection.Failure
        let submitting = formID != nil && form?.id == formID
        switch (failure?.code, failure?.reason) {
        case (401, _), (403, _):
            reset()
            notice = "身份或权限已变化，请在「连接与同步」中核对连接。"
        case (409, "duplicate_source"):
            report("目录里已有这个来源。", submitting)
        case (409, "source_unreadable"):
            report(SourceReach.refusal, submitting)
        case (429, _):
            report(failure?.reason == "suggestion_limit" ? "待处理的建议已达 20 条，请等管理员处理后再提交。"
                                                         : "请求过于频繁，请稍后再试。", submitting)
        case (404, _), (409, _):
            form = nil
            do {
                try await read(link, filter: filter, stamp: stamp)
                notice = "内容已变化，已重新读取目录。请核对后再操作。"
            } catch {
                guard stamp == generation else { return }
                notice = "内容已变化，请刷新目录。"
            }
        case (400, _):
            report("服务没有接受这次输入，请检查地址和文字。", submitting)
        default:
            report("未能确认结果，请刷新目录核对后再操作。", submitting)
        }
    }

    private func report(_ message: String, _ submitting: Bool) {
        if submitting { formError = message } else { notice = message }
    }
}
