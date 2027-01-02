import SparkCore
import SwiftUI

/// A connected service as this Mac asks it about research.
struct ConnectedResearch: CloudResearchService {
    let api: ServiceConnection

    private func ask<T: Decodable & Sendable>(_ operation: String, _ payload: [String: Any] = [:]) async throws -> T {
        do { return try await api.call(operation, payload) } catch { throw Self.problem(error) }
    }

    static func problem(_ error: any Error) -> any Error {
        switch error {
        case let failure as ServiceConnection.Failure where failure.code == 0: ReadingProblem.lost
        case let failure as ServiceConnection.Failure: ReadingProblem.refused(status: failure.code, reason: failure.reason)
        case let failure as URLError:
            switch failure.code {
            case .cancelled: CancellationError()
            // None of these sent anything.
            case .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed: ReadingProblem.unreachable
            default: ReadingProblem.lost
            }
        case is DecodingError: ReadingProblem.unreadable
        default: error
        }
    }

    func researchState() async throws -> CloudResearchState { try await ask("capabilities") }
    func researchTasks() async throws -> [CloudResearchTask] {
        let list: CloudResearchList = try await ask("research_list")
        return list.items
    }
    func prepareResearch(_ materials: [String], question: String) async throws -> CloudResearchOffer {
        try await ask("research_prepare", ["materials": materials, "question": question])
    }
    func startResearch(_ task: ResearchTask, model: CloudResearchCapability.Model?) async throws -> ResearchProgress { try await ask("research_start", task.payload(model)) }
    func stopResearch(_ id: UUID) async throws -> ResearchProgress { try await ask("research_stop", ["id": id.uuidString]) }
    func researchFindings(_ id: UUID, after: Int) async throws -> CloudResearchFindings {
        try await ask("research_findings", ["id": id.uuidString, "after": after])
    }
    func researchShelf(query: String, after: String) async throws -> SparkCore.ShelfPage {
        try await ask("shelf", ["query": query, "today": 0, "after": after, "owned": "mine"])
    }
}

/// 「云端研究」 on the page of research. It stays there without a service too, and says what is missing.
struct CloudResearchSection: View {
    let links: [ServiceLink]
    @State private var chosen = ""
    private var link: ServiceLink? { links.first { $0.id == chosen } ?? links.first }

    var body: some View {
        if let link {
            CloudResearchDesk(link: link) {
                if links.count > 1 {
                    Picker("服务", selection: Binding { link.id } set: { chosen = $0 }) { ForEach(links) { Text($0.label).tag($0.id) } }
                        .secondaryPicker().labelsHidden().fixedSize()
                }
            }.id(link.connectionSession)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                PageHeading("云端研究")
                Text("还没有连接Spark Cloud或Spark Team。在“资料与服务”里连接后，就能在这里发起研究，关上Mac也会继续。")
                    .foregroundStyle(Theme.muted).padding(.vertical, 10)
            }
        }
    }
}

private struct CloudResearchDesk<Choice: View>: View {
    let link: ServiceLink
    @ViewBuilder let choice: () -> Choice
    @State private var model: CloudResearch
    @State private var writing = false
    @State private var following: CloudResearchTask?
    @State private var ending: CloudResearchTask?
    @State private var report: Report?
    @State private var opening: UUID?
    @State private var note = ""
    @State private var all = false
    private struct Report: Identifiable { let id: String; let text: String }

    init(link: ServiceLink, @ViewBuilder choice: @escaping () -> Choice) {
        (self.link, self.choice) = (link, choice)
        _model = State(initialValue: CloudResearch(ConnectedResearch(api: link.api), isPhone: false))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PageHeading(text: "云端研究") {
                choice()
                if model.loading { ProgressView().controlSize(.small) }
                PageLink("刷新") { Task { await model.load() } }
                if model.canBegin { PageLink(model.uncertain == nil ? "发起研究" : "继续刚才的发起") { writing = true }.accessibilityIdentifier("research.cloud.new") }
            }
            Group {
                if let problem = model.problem { Text(problem) }
                if let words = model.entry?.words { Text(words) }
                if !note.isEmpty { Text(note) }
            }.foregroundStyle(Theme.gold).fixedSize(horizontal: false, vertical: true).padding(.vertical, 6)
            if let tasks = model.tasks {
                if tasks.isEmpty { Text("还没有云端研究。由\(link.name)完成，关上Mac也会继续。").foregroundStyle(Theme.muted).padding(.vertical, 10) }
                ForEach(tasks.prefix(all ? .max : 5)) { row($0) }
                if tasks.count > 5 { PageLink(all ? "收起" : "全部\(tasks.count)项") { all.toggle() } }
            }
        }
        .task {
            await model.load()
            while !Task.isCancelled {
                guard (try? await Task.sleep(for: .seconds(20))) != nil else { return }
                if model.isWatching { await model.load() }
            }
        }
        .sheet(isPresented: $writing) { CloudResearchSheet(model: model) }
        .sheet(item: $following) { CloudFindingsSheet(link: link, model: model, task: $0) }
        .sheet(item: $report) { ResearchReading(report: $0.text, notebook: nil) }
        .confirmationDialog("停止这项研究？", isPresented: Binding { ending != nil } set: { if !$0 { ending = nil } }, presenting: ending) { task in
            Button("停止", role: .destructive) { Task { await model.stop(task) } }
        } message: { Text($0.kind == .topic ? "停止后不能接着做，已经花掉的费用不会退回。" : "停止后不再查看新资料，已有的发现会保留。") }
    }

    private func row(_ task: CloudResearchTask) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(task.question.replacing("\n", with: "、")).font(.system(size: 15, weight: .medium)).lineLimit(2).textSelection(.enabled)
                Text((task.kind == .topic ? "专题研究，" : "定期跟踪，") + task.words
                     + (task.kind == .topic ? "。\(task.materials)篇资料，\(task.spending)，上限\(CloudResearch.dollars(task.limit))" : ""))
                    .font(.system(size: 13)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if let result = task.progress.result { PageLink(opening == task.id ? "正在打开…" : "看报告") { open(result, of: task) }.disabled(opening != nil) }
            if task.kind == .tracking { PageLink("看发现") { following = task } }
            if task.isOpen { PageLink(model.stopping.contains(task.id) ? "正在停止…" : "停止") { ending = task }.disabled(model.stopping.contains(task.id)) }
        }.padding(.vertical, 9)
    }

    private func open(_ id: String, of task: CloudResearchTask) {
        (opening, note) = (task.id, "")
        Task {
            defer { opening = nil }
            do {
                let document = try await link.api.read(id)
                // The title of the article stands over the reading, and its text begins below it.
                let body = document.body ?? ""
                report = Report(id: id, text: body.hasPrefix("# ") ? body : "# " + document.title + "\n\n" + body)
            } catch { note = "报告没有打开。" + CloudResearch.words(ConnectedResearch.problem(error)) }
        }
    }
}

/// What is asked, of which articles, and at what price. Nothing starts before the person has seen the price.
private struct CloudResearchSheet: View {
    @Bindable var model: CloudResearch
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var items = [ShelfItem]()
    @State private var next: String?
    @State private var problem = ""
    @State private var loading = true
    @State private var full = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("发起云端研究").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction).disabled(model.busy)
            }
            if let words = model.entry?.words { Text(words).foregroundStyle(Theme.gold).fixedSize(horizontal: false, vertical: true) }
            Group {
                if model.entry == .ready, model.canTrack {
                    Picker("", selection: $model.kind) {
                        Text("专题研究").tag(ResearchTask.Kind.topic)
                        Text("定期跟踪").tag(ResearchTask.Kind.tracking)
                    }.pickerStyle(.segmented).secondaryPicker().labelsHidden().fixedSize()
                }
                TextField(model.kind == .topic ? "想弄清什么问题？" : "要跟踪的名称，用顿号或逗号隔开", text: $model.question, axis: .vertical).lineLimit(2...6).textFieldStyle(.roundedBorder)
                Text(about).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if model.kind == .topic { materials }
            }.disabled(model.busy || model.uncertain != nil)
            if model.kind == .topic, let offer = model.offer, offer.canStart { price(offer) }
            if let note = model.note { Text(note).foregroundStyle(Theme.gold).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                if model.busy { ProgressView().controlSize(.small) }
                // No default button: Return in one of the fields must not start anything.
                Button(action) { act() }.buttonStyle(.borderedProminent).disabled(model.uncertain == nil && !model.canPrepare || model.busy)
                    .accessibilityIdentifier("research.cloud.start")
            }
        }
        .padding(22).frame(width: 620)
        .interactiveDismissDisabled(model.busy)
        .task(id: query) {
            if !query.isEmpty, (try? await Task.sleep(for: .milliseconds(350))) == nil { return }
            await load()
        }
    }

    private var about: String {
        if model.kind == .topic { return "只用你选的资料，由你在服务上选的模型整理，写成一份带原文依据的报告。" }
        return "每个名称2到60个字。每天看一次你在服务上的新资料，不花模型费用，一年后到期。" + (model.hasSmallModel ? "先按名称查找，再由服务上的小模型补查。" : "只按名称查找，换了说法的资料可能会漏掉。")
    }

    private var materials: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField("搜索服务上自己的文章", text: $query).textFieldStyle(.roundedBorder)
                Text("已选\(model.picked.count)/\(model.most)篇").monospacedDigit().foregroundStyle(.secondary)
            }
            if full || model.picked.count > model.most { Text(model.tooMany).foregroundStyle(Theme.gold) }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(items, id: \.materialName) { item in
                        Toggle(isOn: Binding { model.has(item) } set: { _ in full = !model.toggle(item) }) {
                            Text(item.title).lineLimit(1).truncationMode(.middle)
                        }.toggleStyle(.checkbox).frame(minHeight: 28)
                    }
                    if let next { Button("更多") { Task { await more(next) } }.buttonStyle(.link).padding(.vertical, 6) }
                    if loading, items.isEmpty { ProgressView().controlSize(.small).padding(8) }
                    if !problem.isEmpty { Text(problem).foregroundStyle(Theme.gold) }
                    if !loading, items.isEmpty, problem.isEmpty { Text(query.isEmpty ? "服务上还没有你自己的文章。" : "没有找到。").foregroundStyle(.secondary) }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
            }.frame(height: 220).background(Theme.soft, in: .rect(cornerRadius: 9))
            if !model.left.isEmpty {
                Text("这些不能用于研究，不会包括在内：" + model.left.map(\.title).joined(separator: "、")).font(.callout).foregroundStyle(Theme.gold).lineLimit(3)
            }
        }
    }

    private func price(_ offer: CloudResearchOffer) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("最多花费\(CloudResearch.dollars(offer.most))，今天还能用\(CloudResearch.dollars(offer.left))").font(.headline)
            Text("模型\(offer.model.name)，会用\(offer.usable.count)篇资料。上限按最坏情况计算，实际按模型服务商的账单向你收取，到上限就停。"
                 + (offer.takesLonger ? "今天的额度可能不够，没做完的明天接着做。" : "") + (offer.skipped > 0 ? "有\(offer.skipped)个段落太长，不会用到。" : ""))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(12).background(Theme.soft, in: .rect(cornerRadius: 9))
    }

    private var action: String {
        if model.busy { return "请稍候…" }
        if model.uncertain != nil { return "再试一次" }
        if model.kind == .tracking { return "开始跟踪" }
        return model.offer?.canStart == true ? "同意并开始" : "核对资料和费用"
    }

    private func act() {
        Task {
            if model.uncertain == nil, model.kind == .topic, model.offer?.canStart != true { await model.prepare() }
            else if await model.start() { dismiss() }
        }
    }

    private func load() async {
        let asked = query
        loading = true
        do {
            let page = try await model.service.researchShelf(query: asked, after: "")
            guard asked == query, !Task.isCancelled else { return }
            (items, next, problem) = (page.items, page.next, "")
        } catch {
            guard asked == query, !Task.isCancelled else { return }
            (items, next, problem) = ([], nil, CloudResearch.words(error))
        }
        loading = false
    }

    private func more(_ after: String) async {
        let asked = query
        do {
            let page = try await model.service.researchShelf(query: asked, after: after)
            guard asked == query, next == after else { return }
            items += page.items.filter { item in !items.contains { $0.materialName == item.materialName } }
            next = page.next == after ? nil : page.next
        } catch { if asked == query, next == after { problem = CloudResearch.words(error) } }
    }
}

/// What tracking found, the newest first.
private struct CloudFindingsSheet: View {
    let link: ServiceLink
    let model: CloudResearch
    let task: CloudResearchTask
    @Environment(\.dismiss) private var dismiss
    @State private var found: CloudResearchFound?
    @State private var problem = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("跟踪发现").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text(task.question.replacing("\n", with: "、")).foregroundStyle(.secondary).lineLimit(3)
            if !problem.isEmpty { Text(problem).foregroundStyle(Theme.gold) }
            if let found {
                if let note = found.note(smallModel: model.hasSmallModel) { Text(note).font(.callout).foregroundStyle(.secondary) }
                if found.items.isEmpty { Text(task.isOpen ? "还没有发现。每天查看一次新资料。" : "跟踪期间没有发现。").foregroundStyle(.secondary) }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(found.items) { item in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.title.flatMap { $0.isEmpty ? nil : $0 } ?? "已移除的资料").textSelection(.enabled)
                                Text(item.words + "，" + Date(timeIntervalSince1970: Double(item.at)).formatted(date: .abbreviated, time: .omitted))
                                    .font(.callout).foregroundStyle(.secondary)
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            } else if problem.isEmpty { ProgressView().controlSize(.small) }
            Spacer(minLength: 0)
        }
        .padding(22).frame(width: 560, height: 460)
        .task {
            do { found = try await model.findings(task.id) } catch { if !Task.isCancelled { problem = CloudResearch.words(error) } }
        }
    }
}
