import SparkMobile
import SwiftUI
import os

extension Workspace {
    /// What was read or clipped lately, as far as 「最近关注」 may send it. Only articles of this Mac's library.
    func focusReadings(now: Date = .now) -> [DeskFocus.Reading] {
        guard isLocal else { return [] }
        let since = now.addingTimeInterval(-DeskFocus.window)
        let readable = articles.filter(maySend)
        let opened = journal?.lastReadingDates(for: readable.map(\.id)) ?? [:]
        return readable.compactMap { article in
            let read = opened[article.id].flatMap { $0 >= since ? $0 : nil }
            let clipped = article.kind == "剪藏" ? article.meta.collected.flatMap { $0 >= since ? $0 : nil } : nil
            guard let moment = [read, clipped].compactMap({ $0 }).max() else { return nil }
            return .init(id: article.id, title: article.title, source: article.source, words: article.focusWords,
                         moment: moment, isClipped: clipped != nil, isMarked: noted(article))
        }
    }

    /// Not the person's own notes and reports, nor what was folded away or held back.
    func maySend(_ article: Article) -> Bool {
        !["报告", "简报", "随手记"].contains(article.kind) && !isFolded(article) && ResearchInspection.access(article) == .normal
    }

    /// The person's own articles of the last year that name an institution in their source or title.
    func focusNaming(_ name: String, now: Date = .now) -> [DeskFocus.Reading] {
        guard isLocal else { return [] }
        let since = now.addingTimeInterval(-365 * 86_400)
        return articles.compactMap { article in
            guard maySend(article), let moment = article.meta.published ?? article.meta.collected ?? article.modified, moment >= since,
                  article.source.localizedCaseInsensitiveContains(name) || article.title.localizedCaseInsensitiveContains(name) else { return nil }
            return .init(id: article.id, title: article.title, source: article.source, words: article.focusWords, moment: moment)
        }
    }

    /// The model chosen for reviews, reached as every other request of the Mac is, so that its ledger counts it too.
    func focusModel() -> (model: DeskFocus.Model?, problem: String) {
        guard let jobs else { return (nil, "请先打开本机资料库。") }
        let name = jobs.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard jobs.provider != .local, !name.isEmpty else { return (nil, "请在「我的 → 助手与模型」为复盘选一个云端模型。") }
        let connection = ModelConnection(provider: jobs.provider, model: name)
        guard let key = try? connection.checkedSecret(), !key.isEmpty else { return (nil, "这个模型还没有保存密钥。") }
        let choice = ModelChoice(provider: jobs.provider == .claude ? .anthropic : jobs.provider == .router ? .openRouter : .compatible,
                                 model: name, base: connection.base)
        return (.init(choice, key: key) { request in
            // GitHub's search is no call of the model and stays out of its ledger.
            if request.url?.host() == "api.github.com" {
                let answer = try await ModelConnection.send(request)
                return (data: answer.0, status: answer.1)
            }
            let sent = OSAllocatedUnfairLock(initialState: false)
            do {
                let answer = try await ModelUsage.perform(connection, request: request) {
                    sent.withLock { $0 = true }
                    return try await ModelConnection.send($0)
                }
                return (data: answer.0, status: answer.1)
            } catch where !sent.withLock({ $0 }) && !(error is CancellationError) {
                // The ledger refused, for a monthly limit or a missing price. Nothing left, so nothing is counted.
                throw Spending.Unsent(errorDescription: error.localizedDescription)
            }
        }, "")
    }

    /// Starts what is due. Safe to call again and again.
    func updateFocus(_ desk: DeskFocus) {
        guard isLocal, let found = focusModel().model else { return }
        let allowed: @MainActor () -> Bool = { [weak self] in self?.focusModel().model?.choice == found.choice }
        let quotes = focusReadings().filter(\.isMarked).prefix(12).flatMap { reading in
            // Only what was marked in the text, never what the person wrote about it.
            articles.first { $0.id == reading.id }.map { extracts($0).filter { $0.target != "reflection" }.prefix(2).map { String($0.text.prefix(120)) } } ?? []
        }
        desk.update(found, quotes: Array(quotes), readings: { [weak self] in self?.focusReadings() ?? [] }, stillAllowed: allowed)
        desk.updateOrgs(found, naming: { [weak self] in self?.focusNaming($0) ?? [] }, stillAllowed: allowed)
    }
}

extension Article {
    /// The beginning of the article. Empty where that would be the person's own words.
    var focusWords: String {
        let words = summary.isEmpty ? sections.first ?? "" : summary
        let own = excerpts.filter { $0.target == "reflection" }.map(\.text) + [remark]
        let start = String(words.prefix(40))
        return own.contains { !$0.isEmpty && !start.isEmpty && $0.contains(start) } ? "" : words
    }
}

/// Kept beside the app's own data, never inside the library of the person. One for each library, so that two windows
/// do not both pay for the same day.
@MainActor enum FocusFolder {
    private static var desks = [URL: DeskFocus]()

    static func desk(for library: URL) -> DeskFocus {
        let folder = url(for: library)
        if let desk = desks[folder] { return desk }
        let desk = DeskFocus()
        desk.open(folder)
        desks[folder] = desk
        return desk
    }

    static func url(for library: URL) -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        // The same for the same library on every run.
        let name = library.standardizedFileURL.path.utf8.reduce(UInt64(14_695_981_039_346_656_037)) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
        return support.appendingPathComponent("Spark/focus/" + String(name, radix: 16), isDirectory: true)
    }
}

/// The two in 「今天」: what was found, and a way to the window where they are set.
struct FocusColumn: View {
    let workspace: Workspace
    let desk: DeskFocus
    @State private var showing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ColumnHeading("最近关注")
            ForEach(desk.topics) { topic in
                ColumnLine(title: topic.name, detail: topic.lines.isEmpty ? "" : "\(topic.lines.count) 条变化") { showing = true }
            }
            if desk.topics.isEmpty { Text(desk.step ?? (desk.focus.isOn ? "还没有内容" : "未开启")).font(.system(size: 13)).foregroundStyle(Theme.muted) }
            let changed = desk.orgs.filter { !$0.changes.isEmpty }
            ForEach(changed) { org in ColumnLine(title: org.name, detail: "观点有 \(org.changes.count) 处变化") { showing = true } }
            PageLink("打开") { showing = true }.padding(.top, 6).accessibilityIdentifier("today.focus.open")
        }
        .task { workspace.updateFocus(desk) }
        .sheet(isPresented: $showing) { FocusSheet(workspace: workspace, desk: desk) }
    }
}

struct FocusSheet: View {
    let workspace: Workspace
    let desk: DeskFocus
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var problem = ""
    @State private var limit = ""
    @State private var removed: Org?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("最近关注与机构观点").font(.title3.bold())
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(20)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    settings
                    topics
                    orgs
                }.frame(maxWidth: .infinity, alignment: .leading).padding([.horizontal, .bottom], 20)
            }
        }
        .frame(width: 640, height: 620)
        .onAppear { limit = String(desk.spending.limit) }
    }

    @ViewBuilder private var settings: some View {
        Toggle("联网与花费", isOn: Binding(get: { desk.spending.isOn }, set: { desk.setSpending(on: $0); workspace.updateFocus(desk) }))
            .accessibilityIdentifier("focus.spending")
        Text("开启后，所选模型读你最近两周读过、剪藏的文章标题和开头，以及部分划线；联网搜索只收到主题名称、关键词和机构名称。费用记在「用量与费用」里。")
            .font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
        if desk.spending.isOn {
            HStack {
                Text("每天上限（美元）")
                TextField("每天上限", text: $limit).textFieldStyle(.roundedBorder).frame(width: 80).onSubmit(keepLimit)
                Button("保存", action: keepLimit)
            }
            Text(desk.spending.words()).font(.caption).foregroundStyle(Theme.muted)
        }
        let found = workspace.focusModel()
        if found.model == nil { Text(found.problem).font(.callout).foregroundStyle(Theme.gold) }
    }

    private func keepLimit() {
        if let value = Double(limit), desk.spending.set(limit: value) { problem = ""; workspace.updateFocus(desk) }
        else { problem = "上限请填0.1到100之间的数。" }
    }

    @ViewBuilder private var topics: some View {
        Divider()
        Toggle("最近关注", isOn: Binding(get: { desk.focus.isOn }, set: { desk.setFocus(on: $0); workspace.updateFocus(desk) }))
            .accessibilityIdentifier("focus.topics")
        if !problem.isEmpty { Text(problem).font(.callout).foregroundStyle(Theme.gold) }
        if let step = desk.step { Label(step, systemImage: "hourglass").font(.callout).foregroundStyle(Theme.muted) }
        if let failed = desk.problem {
            HStack { Text(failed).font(.callout).foregroundStyle(Theme.gold); Button("重试") { desk.retry(); workspace.updateFocus(desk) } }
        }
        ForEach(desk.topics) { topic in
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(topic.name).font(.headline)
                    Spacer()
                    Button("不关注这个") { desk.focus.drop(topic.name) }.buttonStyle(.link)
                }
                if !topic.judgement.isEmpty { Text(topic.judgement).foregroundStyle(Theme.muted) }
                ForEach(topic.lines) { line in said(line.text, line.source, line.date, line.link, line.article) }
                ForEach(topic.projects) { project in
                    HStack(alignment: .firstTextBaseline) { Link(project.name, destination: project.link); Text(project.about).font(.caption).foregroundStyle(Theme.muted) }
                }
            }
        }
        ForEach(desk.focus.dropped, id: \.self) { name in
            HStack { Text("\(name)，不关注").font(.caption).foregroundStyle(Theme.muted); Button("撤销") { desk.focus.restore(name) }.buttonStyle(.link) }
        }
    }

    @ViewBuilder private var orgs: some View {
        Divider()
        Text("机构观点").font(.headline)
        HStack {
            TextField("机构名称", text: $name).textFieldStyle(.roundedBorder).frame(width: 240).onSubmit(add)
            Button("添加", action: add).disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        ForEach(desk.orgs) { org in
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(org.name).font(.system(size: 14, weight: .semibold))
                    Spacer()
                    if org.problem != nil { Button("重试") { desk.orgViews.retry(org.id); workspace.updateFocus(desk) }.buttonStyle(.link) }
                    Button("不再跟踪") { removed = org; desk.orgViews.remove(org.id) }.buttonStyle(.link)
                }
                if let trouble = org.problem { Text(trouble).font(.caption).foregroundStyle(Theme.gold) }
                else if org.changes.isEmpty { Text(org.checked == nil ? "还没看过" : "没有看到观点变化").font(.caption).foregroundStyle(Theme.muted) }
                ForEach(org.changes) { change in
                    Text("\(change.who)　\(change.kind)：\(change.summary)").fixedSize(horizontal: false, vertical: true)
                    said("之前：" + change.before.text, change.before.source, change.before.date, change.before.link, change.before.article)
                    said("现在：" + change.after.text, change.after.source, change.after.date, change.after.link, change.after.article)
                }
            }
        }
        if let org = removed {
            HStack { Text("已移除「\(org.name)」").font(.caption).foregroundStyle(Theme.muted); Button("撤销") { desk.orgViews.restore(org); removed = nil }.buttonStyle(.link) }
        }
    }

    private func add() {
        if let refusal = desk.addOrg(name) { problem = refusal } else { name = ""; problem = ""; workspace.updateFocus(desk) }
    }

    /// One sentence and where it comes from: a page on the web, or an article of the person's own.
    private func said(_ text: String, _ source: String, _ date: String, _ link: URL?, _ article: FocusTopic.Article?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            HStack(spacing: 8) {
                Text([source, date].filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption).foregroundStyle(Theme.muted)
                if let link, link.scheme?.lowercased() == "https" { Link("打开网页", destination: link).font(.caption) }
                if let id = article?.key?.id, let own = workspace.articles.first(where: { $0.id == id }) {
                    Button("打开文章") { dismiss(); workspace.open(own) }.buttonStyle(.link).font(.caption)
                }
            }
        }
    }
}
