import SwiftUI

/// What is asked for. The same request gives the prompt that the sheet prices and the one that is sent.
enum ShowWriting: Equatable, Sendable {
    /// `full` writes the summary anew instead of carrying it on.
    case summary(full: Bool)
    /// One theme of the summary, or episodes chosen by hand with an empty name.
    case roundup(topic: String, episodes: Set<String>)
}

struct ShowPlan {
    let show: ShowSummary
    let writing: ShowWriting
    let prompt: String
    /// The summary that is there, and what it says.
    var path: String?
    var text: String?
    var chosen: [ShowSummary.Episode] = []
    /// The number of episodes the model is given.
    let sent: Int
    /// The episodes that the summary has once it is written: those sent now, and in an update those it had.
    var merged: Set<String> = []

    /// The summary of a programme that was written last.
    static func summary(_ articles: [Article], folder: String) -> Article? {
        articles.filter { $0.isShowSummary && $0.showFolder == folder }
            .max { ($0.modified ?? .distantPast, $0.id) < ($1.modified ?? .distantPast, $1.id) }
    }

    /// Nil when there is nothing to send.
    static func make(_ writing: ShowWriting, show: ShowSummary, articles: [Article], library: LocalLibrary) -> ShowPlan? {
        let there = summary(articles, folder: show.folder)?.documents.first?.path
        let text = there.flatMap { try? LibraryWriter.latest(library.location, path: $0) }
        switch writing {
        case .summary(let full):
            guard !show.material.isEmpty else { return nil }
            let page = text.map(ShowSummary.Page.init)
            if !full, let page, page.canUpdate {
                let fresh = page.unmerged(show.material).count
                guard fresh > 0 else { return nil }
                let taken = page.unmerged(show.material).prefix(ShowSummary.listLimit)
                let had = show.material.filter { page.merged.contains($0.title) }
                return .init(show: show, writing: writing, prompt: show.prompt(updating: page), path: there, text: text,
                             sent: taken.count, merged: Set((had + taken).map(\.id)))
            }
            return .init(show: show, writing: writing, prompt: show.prompt(), path: there, text: text,
                         sent: min(show.material.count, ShowSummary.listLimit),
                         merged: Set(show.material.prefix(ShowSummary.listLimit).map(\.id)))
        case .roundup(let topic, let ids):
            let chosen = show.material.filter { ids.contains($0.id) }
            guard chosen.count >= 2, chosen.count <= ShowSummary.topicLimit else { return nil }
            return .init(show: show, writing: writing, prompt: ShowSummary.topicPrompt(show: show.name, topic: topic, episodes: chosen),
                         path: there, text: text, chosen: chosen, sent: chosen.count)
        }
    }

    var isUpdate: Bool {
        if case .summary(false) = writing { return text.map { ShowSummary.Page($0).canUpdate } ?? false }
        return false
    }
}

extension LibraryJobs {
    /// One request to the report model, then one new or replaced file in the folder of the programme.
    func writeAboutShow(_ plan: ShowPlan, workspace: Workspace, approval: ModelConnection,
                        ask: (@Sendable (String) async throws -> String)? = nil,
                        discard: @escaping (URL) throws -> Void = PersonalCatalog.trash,
                        done: @escaping @MainActor (String?) -> Void = { _ in }) {
        guard !busy, let library = workspace.local, accepts(library.location) else { return }
        let target = meetingTarget
        guard target == approval else { importSummary = "模型已变化，请重新确认。"; return }
        guard target.provider != .local, !target.model.isEmpty else {
            importSummary = "请在「我的 → 助手与模型」选一个云端的深度研究与报告模型。"
            return
        }
        let what = if case .summary = plan.writing { "节目总结" } else { "专题汇总" }
        busy = true
        importSummary = ""
        importProgress = "正在写" + what
        task = tracked(what, plan.show.name) { note in
            var written: String?
            defer {
                busy = false
                importProgress = ""
                task = nil
                done(written)
            }
            do {
                if case .summary = plan.writing { _ = try place(for: plan.show, workspace: workspace, library: library) }
                let room = ShowSummary.room(target)
                let answer = if let ask { try await ask(plan.prompt) }
                    else { try await target.manuscriptText(plan.prompt, maxTokens: room.ask, timeout: 600) }
                try Task.checkCancellation()
                guard workspace.jobs === self, service.permits(library.location), meetingTarget == target else { throw LibraryIssue.changed }
                let folderHandle = open(library.location.folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
                guard folderHandle >= 0 else { throw LibraryIssue.changed }
                defer { close(folderHandle) }
                guard flock(folderHandle, LOCK_EX | LOCK_NB) == 0 else { throw LibraryWriter.Failure("资料库正在更新，请稍后重试。") }
                let stored = try store(answer, of: plan, model: target.description, workspace: workspace, library: library, discard: discard)
                written = stored.path
                importSummary = "已保存 " + (stored.path as NSString).lastPathComponent
                if !stored.kept.isEmpty {
                    importSummary += "。旧稿没有移走：" + stored.kept.joined(separator: "；") + "。要不要删请你决定。"
                }
                let fresh = try await LocalLibrary.load(LocalLibrary.scan(library.location), replacing: library)
                if workspace.jobs === self { workspace.reload(fresh) }
            } catch {
                if written == nil {
                    importSummary = Task.isCancelled ? "已停止，没有保存\(what)。" : "\(what)没有完成：" + error.localizedDescription
                    note.failure = importSummary
                }
            }
        }
    }

    /// The newest summary that says where the programme comes from, and else the subscription of the same name.
    private func programmeAddress(of show: ShowSummary, workspace: Workspace, library: LocalLibrary) -> String? {
        let pages = workspace.articles.filter { $0.isShowSummary && $0.showFolder == show.folder }
            .sorted { ($0.modified ?? .distantPast, $0.id) > ($1.modified ?? .distantPast, $1.id) }
        for path in pages.compactMap({ $0.documents.first?.path }) {
            if let text = try? LibraryWriter.latest(library.location, path: path), let found = ShowSummary.source(in: text) { return found }
        }
        return subscriptions.first { $0.title == show.name }.flatMap { ShowSummary.page(of: $0.url) }
    }

    /// Why an old summary stays where it is. Nothing where it may go to the trash.
    func holds(_ page: Article, path: String, text: String, workspace: Workspace, library: LocalLibrary) -> String? {
        let notes = workspace.journal.flatMap { PersonalNotes.all([page], in: $0)[page.id] } ?? .init()
        let state = PersonalLook(page, in: library, notes: notes).state
        var reasons: [String] = []
        if !state.marks.isEmpty { reasons.append("有划线或批注") }
        if !state.reflection.isEmpty || page.hasNotes { reasons.append("有读后感或笔记") }
        if state.starred { reasons.append("加了星标") }
        if state.later { reasons.append("在稍后读里") }
        if !state.tags.isEmpty { reasons.append("加了标签") }
        if ShowSummary.changed(text) { reasons.append("你改过正文") }
        if library.articles.contains(where: { other in
            other.id != page.id && other.documents.contains {
                ShowSummary.links(other.originals[$0.path] ?? $0.markdown, from: $0.path, to: path)
            }
        }) { reasons.append("被别的文章链接") }
        return reasons.isEmpty ? nil : reasons.joined(separator: "、")
    }

    /// Where the new summary goes, which older ones may then go to the trash, and which stay and why.
    /// One programme has one summary; what the person has put something into is theirs to decide about.
    private func place(for show: ShowSummary, workspace: Workspace, library: LocalLibrary) throws
        -> (path: String, old: [String: String], held: [String: String]) {
        var old: [String: String] = [:], held: [String: String] = [:]
        for page in library.articles where page.isShowSummary && page.showFolder == show.folder {
            for path in page.documents.map(\.path) {
                guard let text = try? LibraryWriter.latest(library.location, path: path) else { continue }
                if let reason = holds(page, path: path, text: text, workspace: workspace, library: library) {
                    held[path] = reason
                } else if (try? checkPodcastWrite(workspace, location: library.location, path: path)) != nil {
                    old[path] = text
                } else {
                    held[path] = "现在不能改动"
                }
            }
        }
        return (try show.summaryPath(library, replaceable: Set(old.keys), held: held), old, held)
    }

    private func store(_ answer: String, of plan: ShowPlan, model: String, workspace: Workspace, library: LocalLibrary,
                       discard: (URL) throws -> Void) throws -> (path: String, kept: [String]) {
        let show = plan.show, now = Date()
        switch plan.writing {
        case .summary:
            let (path, old, held) = try place(for: show, workspace: workspace, library: library)
            var kept = held.map { "\(($0.key as NSString).lastPathComponent)（\($0.value)）" }
            let earlier = plan.isUpdate ? plan.text.map { ShowSummary.Page($0).topics(in: show) } ?? [] : []
            let body = try show.pageBody(show.finished(answer, at: path, keeping: earlier).text, at: path, model: model, date: now,
                                         sent: plan.sent, updated: plan.isUpdate, merged: plan.merged,
                                         source: programmeAddress(of: show, workspace: workspace, library: library))
            let inPlace = old[path]
            // The page in that place is put into the trash as a copy first, so writing over it loses nothing.
            if let inPlace {
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: folder) }
                let copy = folder.appendingPathComponent(show.name + "（旧节目总结）.md")
                try Data(inPlace.utf8).write(to: copy)
                try discard(copy)
            }
            try LibraryWriter.write(library.location, path: path,
                                    text: show.file(show.name, material: "节目综述", body: body,
                                                    replacing: inPlace.flatMap { ShowSummary.untouched($0) ? $0 : nil }),
                                    expected: inPlace)
            // Only once the new page is there. One that was changed meanwhile stays.
            for (other, text) in old.sorted(by: { $0.key < $1.key }) where other != path {
                guard (try? LibraryWriter.latest(library.location, path: other)) == text,
                      (try? discard(library.location.folder.appendingPathComponent(other))) != nil else {
                    kept.append("\((other as NSString).lastPathComponent)（没能移到废纸篓）")
                    continue
                }
            }
            return (path, kept.sorted())
        case .roundup(let topic, _):
            let folder = show.topicFolder(library)
            var failure: Error?
            let page = try show.topicPage(answer, topic: topic, episodes: plan.chosen, at: { title in
                do { return try ShowSummary.free(ShowSummary.stem(title), in: folder, library: library) }
                catch { failure = error; return folder + "/专题.md" }
            }, model: model, date: now)
            if let failure { throw failure }
            try LibraryWriter.write(library.location, path: page.path, text: show.file(page.title, material: "专题综述", body: page.body))
            return (page.path, [])
        }
    }
}

/// Shows what one programme is about to send, what it may cost, and asks.
struct ShowSummarySheet: View {
    let workspace: Workspace
    let jobs: LibraryJobs
    let folder: String
    let roundup: Bool
    private let show: ShowSummary?
    @State private var full = false
    @State private var topic = ""
    @State private var chosen = Set<String>()
    @Environment(\.dismiss) private var dismiss
    @Environment(ReaderPreferences.self) private var prefs

    init(workspace: Workspace, jobs: LibraryJobs, folder: String, roundup: Bool) {
        self.workspace = workspace
        self.jobs = jobs
        self.folder = folder
        self.roundup = roundup
        show = ShowSummary(articles: workspace.articles.filter { !workspace.isFolded($0) }, folder: folder)
    }

    private var writing: ShowWriting { roundup ? .roundup(topic: topic, episodes: chosen) : .summary(full: full) }

    var body: some View {
        let target = jobs.meetingTarget
        let plan = show.flatMap { show in
            workspace.local.flatMap { ShowPlan.make(writing, show: show, articles: workspace.articles, library: $0) }
        }
        let page = ShowPlan.summary(workspace.articles, folder: folder)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(roundup ? "专题汇总" : "节目总结").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if let show {
                Text(verbatim: "\(show.name)　·　\(show.episodes.count)期，其中\(show.material.count)期有小结")
                    .foregroundStyle(Theme.muted)
                if roundup { picker(show, page: page) } else { state(show, plan: plan, page: page) }
            } else {
                Text("这个节目还没有可用的单集。").foregroundStyle(Theme.muted)
            }
            Spacer(minLength: 0)
            footer(plan, target: target)
        }
        .padding(20).frame(width: 640, height: roundup ? 620 : 380).background(Theme.paper).foregroundStyle(Theme.ink).tint(prefs.control)
        .buttonStyle(.automatic)
        .onAppear { if !jobs.busy { jobs.importSummary = "" } }
    }

    @ViewBuilder private func state(_ show: ShowSummary, plan: ShowPlan?, page: Article?) -> some View {
        if show.material.isEmpty {
            Text("单集都还没有小结，先整理几期。").foregroundStyle(Theme.muted)
        } else if page != nil {
            Toggle("整篇重写（不沿用现有总结）", isOn: $full).disabled(jobs.busy)
            if let plan, plan.isUpdate, plan.sent > show.material.count - plan.sent {
                Text("新增的期数比已并入的还多，建议勾选「整篇重写」。").font(.callout).foregroundStyle(Theme.gold)
            }
            if let plan {
                Text(plan.isUpdate ? "沿用现有总结，并入新增的\(plan.sent)期。" : "按\(plan.sent)期重新写一篇。").font(.callout)
            } else {
                Text("现有总结已经包含全部单集。要重写请勾选「整篇重写」。").font(.callout)
            }
            Text("只替换由 Spark 生成、之后没改过、没有划线和批注的总结；其余情况旧稿保留，新稿另存。")
                .font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
        } else {
            Text("按\(min(show.material.count, ShowSummary.listLimit))期写一篇：内容总结、长期主线和主题索引。").font(.callout)
        }
    }

    @ViewBuilder private func picker(_ show: ShowSummary, page: Article?) -> some View {
        let topics = page?.documents.first.map { ShowSummary.Page(page?.originals[$0.path] ?? $0.markdown).topics(in: show) } ?? []
        if !topics.isEmpty {
            Picker("节目总结里的主线", selection: Binding { topic } set: { name in
                topic = name
                chosen = Set(topics.first { $0.name == name }?.ids.prefix(ShowSummary.topicLimit) ?? [])
            }) {
                Text("手选单集").tag("")
                ForEach(topics, id: \.name) { Text("\($0.name)（\($0.ids.count)期）").tag($0.name) }
            }.disabled(jobs.busy)
        }
        Text("已选\(chosen.count)期（2至\(ShowSummary.topicLimit)期）").font(.callout).foregroundStyle(Theme.muted)
        List(show.material) { episode in
            Toggle(isOn: Binding { chosen.contains(episode.id) } set: { on in
                if on { chosen.insert(episode.id) } else { chosen.remove(episode.id) }
            }) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: episode.title).lineLimit(2)
                    if !episode.day.isEmpty { Text(episode.day).font(.caption).foregroundStyle(Theme.muted) }
                }
            }.disabled(jobs.busy)
        }.scrollContentBackground(.hidden).background(Theme.sidebar, in: .rect(cornerRadius: 8))
    }

    @ViewBuilder private func footer(_ plan: ShowPlan?, target: ModelConnection) -> some View {
        let usable = target.provider != .local && !target.model.isEmpty
        VStack(alignment: .leading, spacing: 6) {
            if target.provider == .local {
                Text("整档节目的材料本地模型放不下。请在「我的 → 助手与模型」把深度研究与报告改为云端模型。").font(.callout).foregroundStyle(Theme.gold)
            } else if let plan {
                Text(ShowSummaryCost.text(plan, target: target)).font(.caption).foregroundStyle(Theme.muted)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("show.cost")
            }
            HStack {
                if jobs.busy { ProgressView().controlSize(.small) }
                Text(verbatim: jobs.busy ? jobs.importProgress : jobs.importSummary).lineLimit(2).foregroundStyle(Theme.muted)
                Spacer()
                if jobs.busy {
                    Button("停止") { jobs.task?.cancel() }
                } else {
                    Button("发送并生成") {
                        guard let plan else { return }
                        jobs.writeAboutShow(plan, workspace: workspace, approval: target)
                    }.buttonStyle(.borderedProminent).disabled(plan == nil || !usable).accessibilityIdentifier("show.write")
                }
            }
        }
    }
}

enum ShowSummaryCost {
    static func text(_ plan: ShowPlan, target: ModelConnection, ledger: ModelUsage.Store = ModelUsage.store) -> String {
        let topic = if case .roundup = plan.writing { true } else { false }
        let estimate = ShowSummary.estimate(plan.prompt, topic: topic, target: target)
        var lines = ["模型：\(target.description)",
                     (plan.isUpdate ? "发送节目名、现有总结、新增\(plan.sent)期的要点节选，和最近\(min(plan.show.material.count, ShowSummary.listLimit))期的标题与一句话小结。"
                        : "发送节目名和\(plan.sent)期的标题、小结与要点节选。") + "不发送字幕、音视频和批注。",
                     "调用1次；回复超长被截断时加大上限再调1次。约输入\(estimate.input) token、输出\(estimate.output) token。"]
        if let rate = (try? ledger.read())?.rates[ModelUsage.key(target)] ?? ModelUsage.reference(target) {
            let cost = ShowSummary.costs(estimate, rate: rate)
            lines.append("估计费用约\(ShowSummary.price(cost.usual))，最多约\(ShowSummary.price(cost.most))（\(rate.label)）。")
        } else {
            lines.append("这个模型还没有定价，无法估算费用。可在「用量与费用」里填写单价。")
        }
        return lines.joined(separator: "\n")
    }
}
