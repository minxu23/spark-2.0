import SparkCore
import SparkMobile
import SwiftUI

/// 「云端研究」: what Team or Cloud looks into by itself. It is pushed on the stack of 「复盘」.
struct CloudResearchPage: View {
    let connection: Connection
    @Environment(\.sparkForm) private var form
    @State private var model: CloudResearch?

    var body: some View {
        Group {
            if let model { CloudResearchRows(connection: connection, model: model) } else {
                List {
                    Note(text: connection.service == .personal
                         ? "现在连接的是自己的Mac。云端研究要连接Spark Cloud或Spark Team，关上这台设备和Mac也会继续。"
                         : "还没有连接Spark Cloud或Spark Team。在“我的”里连接后，就能在这里发起研究，关上这台设备也会继续。").plainRow()
                }.pageList()
            }
        }
        .smallTitle("云端研究")
        .onAppear {
            if model == nil, let service = connection.cloudResearch { model = CloudResearch(service, isPhone: form == .phone) }
        }
        .onChange(of: form) { model?.isPhone = form == .phone }
    }
}

private struct CloudResearchRows: View {
    let connection: Connection
    @Bindable var model: CloudResearch
    @State private var writing = false
    @State private var opened: ReaderPage?
    @State private var following: CloudResearchTask?
    @State private var ending: CloudResearchTask?
    @Environment(\.scenePhase) private var phase

    var body: some View {
        List {
            if let problem = model.problem {
                Note(text: problem, action: ("重试", { Task { await model.load() } })).plainRow()
            }
            if let words = model.entry?.words { Note(text: words).plainRow() }
            if model.canBegin {
                VStack(alignment: .leading, spacing: 10) {
                    Button(model.uncertain == nil ? "发起研究" : "继续刚才的发起") { writing = true }.buttonStyle(StudyAction())
                    FormWords("由\(connection.service.title)完成，关上这台设备也会继续。").font(.meta)
                }.padding(.vertical, 8).plainRow()
            }
            if let tasks = model.tasks {
                ForEach(tasks) { row($0).plainRow() }
                if tasks.isEmpty { FormWords("还没有云端研究。").plainRow() }
            } else if model.loading, model.state == nil {
                ProgressView("正在读取…").frame(maxWidth: .infinity).plainRow()
            }
        }
        .pageList()
        .refreshable { await model.load() }
        .task(id: phase) {
            guard phase == .active else { return }
            await model.load()
            while !Task.isCancelled {
                guard (try? await Task.sleep(for: .seconds(20))) != nil else { return }
                if model.isWatching { await model.load() }
            }
        }
        .sheet(isPresented: $writing) { CloudResearchForm(model: model) }
        .navigationDestination(item: $opened) { ReaderView(page: $0) }
        .navigationDestination(item: $following) { task in
            CloudFindingsPage(connection: connection, model: model, task: task).pageBar()
        }
    }

    private func row(_ task: CloudResearchTask) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(simplified: task.kind == .topic ? "专题研究" : "定期跟踪").font(.meta).foregroundStyle(Color.tone(.muted))
            Text(verbatim: task.question.replacing("\n", with: "、")).font(.callout.weight(.medium)).lineLimit(3)
            Text(simplified: task.words).font(.meta).foregroundStyle(Color.tone(task.progress.state == .refused || task.progress.state == .failed ? .warm : .muted))
            if task.kind == .topic {
                Text(simplified: "\(task.materials)篇资料，\(task.spending)，上限\(CloudResearch.dollars(task.limit))")
                    .font(.meta).foregroundStyle(Color.tone(.muted))
            }
            StudyActions {
                if let report = task.progress.result {
                    Button("看报告") { opened = connection.page(kind: .doc, id: report, title: task.question, updated: Int(task.progress.at)) }
                }
                if task.kind == .tracking { Button("看发现") { following = task } }
                if task.isOpen {
                    // On the button itself, so that an iPad points at it.
                    Button(model.stopping.contains(task.id) ? "正在停止…" : "停止") { ending = task }.disabled(model.stopping.contains(task.id))
                        .confirmationDialog("停止这项研究？", isPresented: Binding { ending?.id == task.id } set: { if !$0 { ending = nil } }, titleVisibility: .visible) {
                            Button("停止", role: .destructive) { Task { await model.stop(task) } }
                        } message: { Text(task.kind == .topic ? "停止后不能接着做，已经花掉的费用不会退回。" : "停止后不再查看新资料，已有的发现会保留。") }
                }
            }.buttonStyle(RoomyButton())
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 10)
    }
}

/// What is asked, of which articles, and at what price. Nothing starts before the person has seen the price.
private struct CloudResearchForm: View {
    @Bindable var model: CloudResearch
    @Environment(\.dismiss) private var dismiss
    @FocusState private var typing: Bool

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    if let words = model.entry?.words { Section { FormWords(words) } }
                    Section {
                        if model.entry == .ready, model.canTrack {
                            Picker("方式", selection: $model.kind) {
                                Text("专题研究").tag(ResearchTask.Kind.topic)
                                Text("定期跟踪").tag(ResearchTask.Kind.tracking)
                            }.pickerStyle(.segmented)
                        }
                        TextField(model.kind == .topic ? "想弄清什么问题？" : "要跟踪的名称，每行一个", text: $model.question, axis: .vertical).lineLimit(3...8).focused($typing)
                    } footer: { Text(simplified: about).fixedSize(horizontal: false, vertical: true) }
                    if model.kind == .topic { materials }
                }
                .disabled(model.busy || model.uncertain != nil)
                if model.kind == .topic, let offer = model.offer, offer.canStart { price(offer) }
                Section {
                    if let note = model.note { Text(simplified: note).foregroundStyle(Color.tone(.warm)).fixedSize(horizontal: false, vertical: true) }
                    Button(action) { act() }.buttonStyle(PrimaryButton()).disabled(model.uncertain == nil && !model.canPrepare || model.busy)
                }
                .listRowBackground(Color.clear).listRowInsets(EdgeInsets()).listRowSeparator(.hidden)
            }
            .foregroundStyle(Color.tone(.ink))
            .listSectionSpacing(.default)
            .scrollDismissesKeyboard(.interactively)
            .formPage(appearance.palette)
            .smallTitle("发起云端研究")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
        }
        .interactiveDismissDisabled(model.busy)
    }

    private var about: String {
        if model.kind == .topic { return "只用你选的资料，由你在服务上选的模型整理，写成一份带原文依据的报告。" }
        return "每个名称2到60个字。每天看一次你在服务上的新资料，不花模型费用，一年后到期。" + (model.hasSmallModel ? "先按名称查找，再由服务上的小模型补查。" : "只按名称查找，换了说法的资料可能会漏掉。")
    }

    @ViewBuilder private var materials: some View {
        Section {
            NavigationLink { CloudMaterialPicker(model: model) } label: {
                LabeledContent("选择资料", value: model.picked.isEmpty ? "未选" : "\(model.picked.count)篇")
            }
            if model.picked.count > model.most { FormWords(model.tooMany) }
            ForEach(model.left, id: \.key) { item in
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: item.title).lineLimit(2)
                    FormWords("这篇不能用于研究，不会包括在内").font(.meta)
                }
            }
        } footer: { if model.isPhone { Text(simplified: model.tooMany) } }
    }

    private func price(_ offer: CloudResearchOffer) -> some View {
        Section {
            LabeledContent("模型", value: offer.model.name)
            LabeledContent("最多花费", value: CloudResearch.dollars(offer.most))
            LabeledContent("今天还能用", value: CloudResearch.dollars(offer.left))
        } footer: {
            Text(simplified: "会用\(offer.usable.count)篇资料。上限按最坏情况计算，实际按模型服务商的账单向你收取，到上限就停。"
                 + (offer.takesLonger ? "今天的额度可能不够，没做完的明天接着做。" : "") + (offer.skipped > 0 ? "有\(offer.skipped)个段落太长，不会用到。" : ""))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var action: String {
        if model.busy { return "请稍候…" }
        if model.uncertain != nil { return "再试一次" }
        if model.kind == .tracking { return "开始跟踪" }
        return model.offer?.canStart == true ? "同意并开始" : "核对资料和费用"
    }

    private func act() {
        // The price and the button would stand behind the keyboard.
        typing = false
        Task {
            if model.uncertain == nil, model.kind == .topic, model.offer?.canStart != true { await model.prepare() }
            else if await model.start() { dismiss() }
        }
    }
}

/// The person's own articles on the service.
private struct CloudMaterialPicker: View {
    let model: CloudResearch
    @State private var query = ""
    @State private var items = [ShelfItem]()
    @State private var next: String?
    @State private var problem: String?
    @State private var loading = true
    @State private var full = false

    var body: some View {
        List {
            if full { Note(text: model.tooMany).plainRow() }
            if let problem { Note(text: problem, action: ("重试", { Task { await load() } })).plainRow() }
            ForEach(items, id: \.key) { item in
                let on = model.has(item)
                Button { full = !model.toggle(item) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Image(systemName: on ? "checkmark.circle.fill" : "circle").foregroundStyle(Color.tone(on ? .accent : .muted)).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: item.title).foregroundStyle(Color.tone(.ink)).lineLimit(2)
                            if let source = item.source, !source.isEmpty { Text(verbatim: source).font(.meta).foregroundStyle(Color.tone(.muted)).lineLimit(1) }
                        }
                        Spacer(minLength: 0)
                    }.frame(minHeight: 44).contentShape(.rect)
                }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : []).plainRow()
            }
            if let next { ProgressView().frame(maxWidth: .infinity).plainRow().id(next).task { await more(next) } }
            if loading, items.isEmpty { ProgressView("正在读取…").frame(maxWidth: .infinity).plainRow() }
            if !loading, items.isEmpty, problem == nil { FormWords(query.isEmpty ? "服务上还没有你自己的文章。" : "没有找到。").plainRow() }
        }
        .pageList()
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索自己的文章")
        .smallTitle("已选\(model.picked.count)/\(model.most)篇")
        .task(id: query) {
            if !query.isEmpty, (try? await Task.sleep(for: .milliseconds(350))) == nil { return }
            await load()
        }
    }

    private func load() async {
        let asked = query
        loading = true
        do {
            let page = try await model.service.researchShelf(query: asked, after: "")
            guard asked == query, !Task.isCancelled else { return }
            (items, next, problem) = (page.items, page.next, nil)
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
            items += page.items.filter { item in !items.contains { $0.key == item.key } }
            next = page.next == after ? nil : page.next
        } catch {
            guard asked == query, next == after, !Task.isCancelled else { return }
            (next, problem) = (nil, CloudResearch.words(error))
        }
    }
}

/// What tracking found, the newest first.
private struct CloudFindingsPage: View {
    let connection: Connection
    let model: CloudResearch
    let task: CloudResearchTask
    @State private var found: CloudResearchFound?
    @State private var problem: String?
    @State private var opened: ReaderPage?

    var body: some View {
        List {
            if let problem { Note(text: problem, action: ("重试", { Task { await load() } })).plainRow() }
            FormWords(task.question.replacing("\n", with: "、")).plainRow()
            if let found {
                if let note = found.note(smallModel: model.hasSmallModel) { Note(text: note).plainRow() }
                ForEach(found.items) { item in
                    StudyLine(label: item.words, title: item.title.flatMap { $0.isEmpty ? nil : $0 } ?? "已移除的资料",
                              detail: Date(timeIntervalSince1970: Double(item.at)).formatted(date: .abbreviated, time: .omitted)) {
                        if let target = item.target { opened = connection.page(kind: target.kind, id: target.id, title: item.title ?? "", updated: Int(item.at)) }
                    }.disabled(item.target == nil).plainRow()
                }
                if found.items.isEmpty { FormWords(task.isOpen ? "还没有发现。每天查看一次新资料。" : "跟踪期间没有发现。").plainRow() }
            } else if problem == nil { ProgressView("正在读取…").frame(maxWidth: .infinity).plainRow() }
        }
        .pageList()
        .smallTitle("跟踪发现")
        .refreshable { await load() }
        .task { await load() }
        .navigationDestination(item: $opened) { ReaderView(page: $0) }
    }

    private func load() async {
        do { (found, problem) = (try await model.findings(task.id), nil) }
        catch { if !Task.isCancelled { problem = CloudResearch.words(error) } }
    }
}
