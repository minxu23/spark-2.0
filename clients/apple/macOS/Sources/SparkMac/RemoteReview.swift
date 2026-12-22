import SwiftUI
import SparkCore

typealias ReviewCapabilities = SparkCore.ContinuityCapabilities

extension ReviewCapabilities {
    var supported: Bool { supportsReview }

    static func authorized(_ current: ServiceConnection.Info, for original: ServiceConnection.Info) -> Bool {
        current.workspace == original.workspace && current.member == original.member &&
        current.service == original.service && current.paired == original.paired &&
        ["owner","member"].contains(current.role) && current.continuity?.supported == true
    }
}

struct ReviewOrigin: Hashable, Sendable {
    let kind, id: String
    let rev: Int
}

struct ReviewSource: Codable, Hashable, Sendable {
    let kind, id: String
    let rev: Int
    let section: String
    let paragraph: Int
    let quote: String
    var origin: ReviewOrigin { .init(kind: kind, id: id, rev: rev) }
}

struct ReviewMaterial: Decodable, Sendable {
    let kind, id, title, body, summary: String
    let rev: Int

    func paragraphs(_ section: String) -> [String] {
        SparkText.paragraphs(section == "body" ? body : summary)
    }

    func matches(_ source: ReviewSource) -> Bool {
        guard ["doc","job"].contains(kind), kind == source.kind, id == source.id,
              rev == source.rev, ["body","summary"].contains(source.section) else { return false }
        let lines = paragraphs(source.section)
        return lines.indices.contains(source.paragraph) &&
            SparkText.trimECMAScriptWhitespace(lines[source.paragraph]) ==
            SparkText.trimECMAScriptWhitespace(SparkText.normalizeLineEndings(source.quote))
    }
}

struct ReviewSession: Codable, Sendable {
    struct Message: Codable, Sendable {
        let id, role, text: String
        let sourceIndices: [Int]
    }
    struct Content: Codable, Sendable {
        let title: String
        let messages: [Message]
        let draft: String?
    }
    let version, confirmedAt: Int
    let sources: [ReviewSource]
    let content: Content

    var valid: Bool {
        version > 0 && (1...20).contains(sources.count) &&
        (1...120).contains(content.title.unicodeScalars.count) &&
        !SparkText.trimECMAScriptWhitespace(content.title).isEmpty &&
        content.messages.allSatisfy { message in
            ["user","assistant"].contains(message.role) &&
            message.sourceIndices.allSatisfy { sources.indices.contains($0) }
        }
    }
}

struct ReviewPointer: Decodable, Sendable {
    struct Target: Decodable, Sendable { let kind, id: String }
    let type: String
    let target: Target
    let stateVersion: Int
    let expires, confirmedAt: Int?
    var title: String? = nil
    func accepts(version: Int, now: Int, imported: Bool) -> Bool {
        type == "review" && target.kind == "session" && !target.id.isEmpty &&
        stateVersion > 0 && stateVersion == version && (!imported || (expires ?? 0) > now)
    }
}

struct ReviewEntry: View {
    let link: ServiceLink
    var origin: ReviewOrigin? = nil
    let drafts: PublicationDrafts
    @State private var presented = false

    var body: some View {
        if let origin, link.info.continuity?.supportsPersonal == true {
            RemotePersonal(link:link, origin:origin, drafts:drafts).id(link.connectionSession)
        }
        if link.info.continuity?.supported == true && ["owner","member"].contains(link.info.role) {
            Button(origin == nil ? "最近复盘" : "选段复盘") { presented = true }
                .sheet(isPresented: $presented) {
                    RemoteReview(link: link, origin: origin)
                }
                .onDisappear { presented = false }
        }
    }
}

/// Retry only a lost transport response, with the same request and session IDs.
enum ReviewDelivery {
    @MainActor
    static func send<T: Sendable>(_ operation: @MainActor () async throws -> T) async throws -> T {
        do { return try await operation() }
        catch let failure as URLError where [.timedOut, .networkConnectionLost].contains(failure.code) {
            try Task.checkCancellation()
            return try await operation()
        }
    }
}

struct RemoteReview: View {
    struct Page: Decodable, Sendable { let items: [ReviewPointer] }
    struct Receipt: Decodable, Sendable { let version: Int; let deleted: Bool? }
    struct Ticket: Decodable, Sendable { let workspace, ref: String; let expires: Int }
    struct Opened {
        let id: String
        let session: ReviewSession
        let materials: [ReviewOrigin:ReviewMaterial]
        let expiry: Int?
    }
    enum Failure: Error { case invalid, changed }

    let link: ServiceLink
    let origin: ReviewOrigin?
    var initialRef: String? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var material: ReviewMaterial?
    @State private var selection: [ReviewSource] = []
    @State private var recent: [ReviewPointer] = []
    @State private var opened: Opened?
    @State private var focus: Int?
    @State private var input = ""
    @State private var ticket: Ticket?
    @State private var draft = ""
    @State private var response = ""
    @State private var syncDraft = false
    @State private var busy = false
    @State private var notice = ""
    @State private var closing = false
    // Text kept by an earlier window needs no second prompt.
    @State private var known = Set<UUID>()
    // Repeated saves reuse these IDs, so a lost receipt never creates a second session or note.
    @State private var newSession = UUID().uuidString
    @State private var savingSession = false
    @State private var note = (id:UUID().uuidString, text:"")
    @State private var confirm = false
    @State private var generation = UUID()
    @State private var operation: Task<Void,Never>?
    private var palette: AppPalette { PaletteSelection.app.value }
    private var now: Int { Int(Date().timeIntervalSince1970) }
    private var unsaved: ReviewUnsaved { .shared }
    private var account: String { ReviewUnsaved.account(link) }
    private var setAside: [ReviewUnsaved.Entry] { unsaved.added(since:known, account:account) }
    private var hasUnsaved: Bool {
        SparkText.hasVisibleText(response) || SparkText.hasVisibleText(draft) || !setAside.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                Text("复盘  ·  " + link.label).font(.callout).foregroundStyle(.secondary)
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("关闭") {
                    if hasUnsaved { closing = true } else { dismiss() }
                }
                .confirmationDialog("还有未保存的文字", isPresented:$closing) {
                    Button("保留并关闭") { dismiss() }
                    Button("放弃并关闭", role:.destructive) {
                        response = ""
                        draft = ""
                        for entry in setAside { unsaved.remove(entry, account:account) }
                        dismiss()
                    }
                    Button("返回", role:.cancel) {}
                } message: { Text("保留的文字在退出 Spark 前仍可找回。") }
            }
            if !notice.isEmpty { Text(notice).fixedSize(horizontal:false, vertical:true) }
            unsavedText
            Group {
                if let opened {
                    sessionView(opened)
                } else if let material {
                    picker(material)
                } else {
                    Button("刷新最近复盘") { load(nil) }
                    if link.info.continuity?.handoff == true {
                        HStack {
                            TextField("粘贴复盘接力引用", text: $input)
                            Button("导入") {
                                let ref = input.trimmingCharacters(in: .whitespacesAndNewlines)
                                input = ""
                                receive(ref)
                            }.disabled(input.isEmpty)
                        }
                    }
                    List(recent.indices, id: \.self) { index in
                        let item = recent[index]
                        Button {
                            run { try await restore(item, imported: false) }
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(verbatim: item.title ?? "复盘会话").lineLimit(1)
                                Text(Date(timeIntervalSince1970: Double(item.confirmedAt ?? 0)), style: .date)
                                    .font(.caption).foregroundStyle(.secondary)
                            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }.buttonStyle(.plain).padding(.vertical, 4)
                    }
                }
            }.disabled(busy)
        }
        .padding(22).frame(width: 660, height: 550)
        .background(Theme.adaptive(palette.soft, 0x222321))
        .tint(palette.controlColor)
        .onAppear {
            known = Set(unsaved.entries(account).map(\.id))
            if let initialRef { receive(initialRef) } else { load(origin) }
        }
        .onDisappear { reset() }
        .interactiveDismissDisabled(hasUnsaved)
        .onChange(of: phase) { _, value in
            // Check access again as soon as the user returns.
            guard value == .active else { return }
            let token = generation
            Task { _ = await check(token) }
        }
        .task {
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                if let ticket, ticket.expires <= now { self.ticket = nil }
                if let expiry = opened?.expiry, expiry <= now { reset(); notice = Self.denied }
            }
        }
        .task(id: generation) {
            let token = generation
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
                guard await check(token) else { return }
            }
        }
    }

    private static let denied = "无法确认访问权限、版本或引用有效性。请重新加载，保存前先检查最近复盘。"
    private static let offline = "暂时连不上服务，无法核对最新状态。你写的内容仍在。"

    /// Returns false when this generation should stop checking.
    private func check(_ token: UUID) async -> Bool {
        guard token == generation else { return false }
        guard !busy else { return true }
        do {
            try await checkAccount()
            if let opened {
                let latest = try await fetch(opened.id)
                guard latest.version == opened.session.version else { throw Failure.changed }
                _ = try await verify(latest)
            } else if let origin, material != nil {
                _ = try await read(origin)
            } else if !recent.isEmpty {
                let page: Page = try await link.api.call("continuity_list", ["type":"review","limit":20])
                try Task.checkCancellation()
                if generation == token { recent = page.items.filter { $0.accepts(version:$0.stateVersion, now:now, imported:false) } }
            }
            if generation == token && notice == Self.offline { notice = "" }
            return generation == token
        } catch {
            guard !Task.isCancelled, generation == token, !busy else { return generation == token }
            fail(error, message:Self.offline)
            return generation == token
        }
    }

    @ViewBuilder private var unsavedText: some View {
        ForEach(unsaved.entries(account)) { entry in
            VStack(alignment: .leading, spacing: 6) {
                Text("未保存的文字").font(.callout).foregroundStyle(.secondary)
                Text(verbatim: entry.text).lineLimit(3).textSelection(.enabled)
                HStack {
                    if opened != nil && !SparkText.hasVisibleText(response) {
                        Button("继续编辑") { response = entry.text; unsaved.remove(entry, account:account) }
                    }
                    Button("复制") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(entry.text, forType:.string)
                    }
                    Button("放弃", role:.destructive) { unsaved.remove(entry, account:account) }
                }
            }.padding(.vertical, 4)
        }
    }

    private func picker(_ item: ReviewMaterial) -> some View {
        VStack(alignment: .leading) {
            Text(item.title).lineLimit(2)
            List {
                ForEach(["body","summary"], id: \.self) { section in
                    let lines = item.paragraphs(section)
                    if !lines.isEmpty {
                        Section(section == "body" ? "正文" : "摘要") {
                            ForEach(lines.indices, id: \.self) { i in
                                let source = ReviewSource(kind:item.kind, id:item.id, rev:item.rev,
                                                          section:section, paragraph:i, quote:lines[i])
                                Toggle(isOn: Binding(get: { selection.contains(source) }, set: { checked in
                                    selection.removeAll { $0 == source }
                                    if checked && selection.count < 20 { selection.append(source) }
                                })) { Text(verbatim: lines[i]) }
                                .disabled(selection.count >= 20 && !selection.contains(source))
                            }
                        }
                    }
                }
            }
            Toggle("同步本次草稿", isOn: $syncDraft)
            if syncDraft { TextField("复盘草稿", text: $draft) }
            Button("保存选段（\(selection.count)/20）") {
                let sources = selection
                let title = String(SparkText.trimECMAScriptWhitespace(item.title).unicodeScalars.prefix(120))
                let content = ReviewSession.Content(title:title.isEmpty ? "选段复盘" : title, messages:[],
                                                    draft:syncDraft && !draft.isEmpty ? draft : nil)
                run {
                    savingSession = true
                    try await save(newSession, 0, sources, content, expiry:nil)
                }
            }.disabled(selection.isEmpty || (syncDraft && draft.unicodeScalars.count > 32000))
        }
    }

    // Use the same AppKit accessibility bridge as the profile rows. SwiftUI
    // link buttons can disappear from the AX tree inside nested scroll views.
    private func reviewLink(_ title: String, id: String, action: @escaping @MainActor () -> Void) -> some View {
        Text(verbatim: title).foregroundStyle(palette.accentColor)
            .fixedSize().padding(.vertical, 2).accessibilityHidden(true)
            .overlay { ProfileRowButton(title: title, help: nil, id: id, action: action) }
    }

    private func sessionView(_ entry: Opened) -> some View {
        let session = entry.session
        return VStack(alignment: .leading, spacing: 14) {
            Text(session.content.title).font(.title2.weight(.medium)).lineLimit(2)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(session.content.messages.indices, id: \.self) { i in
                        let message = session.content.messages[i]
                        VStack(alignment: .leading, spacing: 6) {
                            Text(message.role == "user" ? "我的想法" : "Spark").font(.callout).foregroundStyle(.secondary)
                            Text(verbatim: message.text).font(.body).lineSpacing(4).textSelection(.enabled)
                            if !message.sourceIndices.isEmpty {
                                ScrollView(.horizontal) {
                                    HStack {
                                        ForEach(message.sourceIndices, id: \.self) { index in
                                            reviewLink("查看原段 \(index + 1) ↗", id: "review.locate.\(index)") {
                                                locate(entry, index)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                    if let draft = session.content.draft { Text(verbatim: "同步草稿 · " + draft) }
                    ForEach(session.sources.indices, id: \.self) { i in
                        let source = session.sources[i]
                        VStack(alignment: .leading, spacing: 6) {
                            Button("来源 \(i + 1) · \(source.section == "body" ? "正文" : "小结") 第 \(source.paragraph + 1) 段") { locate(entry, i) }
                                .buttonStyle(.plain).foregroundStyle(.secondary).font(.callout)
                            Text(verbatim: source.quote).lineSpacing(4).textSelection(.enabled)
                        }.padding(.leading, 12).overlay(alignment:.leading) {
                            Rectangle().fill(palette.accentColor.opacity(0.42)).frame(width:2)
                        }
                    }
                }.frame(maxWidth:.infinity, alignment:.leading)
            }
            if let focus {
                let source = session.sources[focus]
                if let item = entry.materials[source.origin] {
                    let lines = item.paragraphs(source.section)
                    Divider()
                    HStack {
                        Text("原文 · " + item.title).lineLimit(1)
                        Spacer()
                        reviewLink("收起原文", id: "review.source.close") { self.focus = nil }
                    }
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment:.leading) {
                                ForEach(lines.indices, id: \.self) { i in
                                    Text(verbatim:lines[i]).textSelection(.enabled)
                                        .lineSpacing(4).padding(.vertical,4).frame(maxWidth:.infinity,alignment:.leading)
                                        .background {
                                            if i == source.paragraph {
                                                palette.accentColor.opacity(0.10)
                                                #if DEBUG
                                                if InstalledWindowCheck.requested {
                                                    ReviewParagraphProbe().allowsHitTesting(false)
                                                }
                                                #endif
                                            }
                                        }.id(i)
                                }
                            }
                        }.onAppear { proxy.scrollTo(source.paragraph, anchor:.center) }
                    }.id(focus)
                }
            }
            HStack {
                TextField("补充我的复盘想法", text: $response, axis: .vertical).lineLimit(1...3)
                Button("保存想法") {
                    if note.text != response { note = (UUID().uuidString, response) }
                    let message = ReviewSession.Message(id:note.id, role:"user", text:response,
                                                     sourceIndices:Array(session.sources.indices))
                    let content = ReviewSession.Content(title:session.content.title,
                        messages:session.content.messages + [message], draft:session.content.draft)
                    run { try await save(entry.id, session.version, session.sources, content, expiry:entry.expiry) }
                }.disabled(!SparkText.hasVisibleText(response) || response.unicodeScalars.count > 32000 ||
                           session.content.messages.count >= 200)
            }
            if let ticket { Text(verbatim:ticket.ref).textSelection(.enabled) }
            HStack {
                Button("最近复盘") { reset(); load(nil) }
                if link.info.continuity?.handoff == true {
                    Button("生成接力引用") {
                        run {
                            let value: Ticket = try await link.api.call("handoff_issue", [
                                "type":"review", "target":target(entry.id), "stateVersion":session.version
                            ])
                            try Task.checkCancellation()
                            guard value.workspace == link.id, value.expires > now else { throw Failure.invalid }
                            ticket = value
                        }
                    }
                }
                Spacer()
                Button("删除会话", role:.destructive) { confirm = true }
                    .confirmationDialog("删除本人这次复盘？", isPresented:$confirm) {
                        Button("删除", role:.destructive) {
                            run {
                                let receipt: Receipt = try await link.api.call("review_delete", [
                                    "target":target(entry.id), "baseVersion":session.version, "request":UUID().uuidString
                                ])
                                try Task.checkCancellation()
                                guard receipt.deleted == true else { throw Failure.invalid }
                                reset()
                            }
                        }
                    }
            }
        }
    }

    private func save(_ id: String, _ version: Int, _ sources: [ReviewSource],
                      _ content: ReviewSession.Content, expiry: Int?) async throws {
        let request = UUID().uuidString
        let receipt: Receipt = try await ReviewDelivery.send {
            guard expiry.map({ $0 > now }) ?? true else { throw Failure.invalid }
            return try await link.api.call("review_save", [
                "target":target(id), "request":request, "baseVersion":version,
                "sources":try wire(sources), "content":try wire(content)
            ])
        }
        guard receipt.version == version + 1 else { throw Failure.invalid }
        try await open(id, version:receipt.version, expiry:expiry)
        ticket = nil
        focus = nil
    }

    private func locate(_ entry: Opened, _ index: Int) {
        run {
            try await open(entry.id, version:entry.session.version, expiry:entry.expiry)
            focus = index
        }
    }

    private func wire<T: Encodable>(_ value: T) throws -> Any {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(value))
    }

    private func target(_ id: String) -> [String:String] { ["kind":"session","id":id] }

    private func load(_ source: ReviewOrigin?) {
        run {
            if let source { material = try await read(source) }
            else if link.info.continuity?.recent == true {
                let page: Page = try await link.api.call("continuity_list", ["type":"review","after":"","limit":20])
                try Task.checkCancellation()
                recent = page.items.filter { $0.accepts(version:$0.stateVersion, now:now, imported:false) }
            }
        }
    }

    private func read(_ source: ReviewOrigin) async throws -> ReviewMaterial {
        guard ["doc","job"].contains(source.kind) else { throw Failure.invalid }
        let item: ReviewMaterial = try await link.api.call("reader", ["kind":source.kind,"id":source.id])
        try Task.checkCancellation()
        guard item.kind == source.kind, item.id == source.id, item.rev == source.rev else { throw Failure.invalid }
        return item
    }

    private func fetch(_ id: String) async throws -> ReviewSession {
        let session: ReviewSession = try await link.api.call("review_get", ["target":target(id)])
        guard session.valid else { throw Failure.invalid }
        return session
    }

    private func verify(_ session: ReviewSession) async throws -> [ReviewOrigin:ReviewMaterial] {
        var items = [ReviewOrigin:ReviewMaterial]()
        for source in session.sources {
            if items[source.origin] == nil { items[source.origin] = try await read(source.origin) }
            guard items[source.origin]?.matches(source) == true else { throw Failure.invalid }
        }
        return items
    }

    private func receive(_ ref: String) {
        run {
            guard link.info.continuity?.supportsHandoff == true else { throw Failure.invalid }
            let pointer: ReviewPointer = try await link.api.call("handoff_resolve", ["ref":ref])
            try await restore(pointer, imported:true)
        }
    }

    private func restore(_ pointer: ReviewPointer, imported: Bool) async throws {
        guard pointer.accepts(version:pointer.stateVersion, now:now, imported:imported) else { throw Failure.invalid }
        try await open(pointer.target.id, version:pointer.stateVersion, expiry:imported ? pointer.expires : nil)
    }

    private func open(_ id: String, version: Int, expiry: Int?) async throws {
        let session = try await fetch(id)
        guard version == session.version else { throw Failure.changed }
        let items = try await verify(session)
        try await checkAccount()
        guard try await fetch(id).version == session.version else { throw Failure.changed }
        try Task.checkCancellation()
        guard expiry.map({ $0 > now }) ?? true else { throw Failure.invalid }
        if draft != session.content.draft { unsaved.keep(draft, session:id, account:account) }
        if let old = opened?.id, old != id {
            unsaved.keep(response, session:old, account:account)
            response = ""
        }
        // The service already has this note when only its receipt was lost.
        if session.content.messages.contains(where: { $0.id == note.id }) && response == note.text { response = "" }
        material = nil
        selection = []
        draft = ""
        savingSession = false
        newSession = UUID().uuidString
        opened = Opened(id:id, session:session, materials:items, expiry:expiry)
        if !SparkText.hasVisibleText(response), let text = unsaved.take(session:id, account:account) { response = text }
    }

    /// Hides everything that came from the service. The user's own unsaved text is set aside first.
    private func reset() {
        unsaved.keep(response, session:opened?.id, account:account)
        unsaved.keep(draft, session:nil, account:account)
        savingSession = false
        newSession = UUID().uuidString
        generation = UUID()
        operation?.cancel()
        operation = nil
        busy = false
        material = nil
        opened = nil
        selection = []
        recent = []
        focus = nil
        input = ""
        draft = ""
        response = ""
        syncDraft = false
        ticket = nil
        confirm = false
    }

    private func checkAccount() async throws {
        let current = try await link.api.capabilities()
        try Task.checkCancellation()
        guard ReviewCapabilities.authorized(current, for:link.info) else { throw Failure.invalid }
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        let token = UUID()
        generation = token
        busy = true
        notice = ""
        operation = Task {
            do {
                try await checkAccount()
                try await action()
                if generation == token { busy = false; operation = nil }
            } catch {
                if generation == token { fail(error, message:"操作未确认，请检查网络后重试。你写的内容仍在。") }
            }
        }
    }

    private func fail(_ error: Error, message: String) {
        busy = false
        operation = nil
        switch ReviewFailure(error) {
        case .retry: notice = message
        case .changed:
            guard let id = opened?.id ?? (savingSession ? newSession : nil) else { reset(); notice = Self.denied; return }
            reload(id, expiry:opened?.expiry)
        case .denied: reset(); notice = Self.denied
        }
    }

    private func reload(_ id: String, expiry: Int?) {
        let token = UUID()
        generation = token
        busy = true
        operation = Task {
            do {
                try await checkAccount()
                try await open(id, version:try await fetch(id).version, expiry:expiry)
                guard generation == token else { return }
                focus = nil
                ticket = nil
                busy = false
                operation = nil
                notice = SparkText.hasVisibleText(response)
                    ? "这次复盘已更新，已载入最新内容。你写的文字仍在，请核对后保存。"
                    : "这次复盘已更新，已载入最新内容。"
            } catch {
                guard generation == token else { return }
                busy = false
                operation = nil
                if ReviewFailure(error) == .denied { reset(); notice = Self.denied }
                else { notice = Self.offline }
            }
        }
    }
}

#if DEBUG
private struct ReviewParagraphProbe: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.identifier = NSUserInterfaceItemIdentifier("review.focusedParagraph")
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {}
}
#endif
