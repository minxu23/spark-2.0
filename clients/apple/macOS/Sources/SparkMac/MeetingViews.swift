import SwiftUI

struct MeetingButton: View {
    let workspace: Workspace
    let articles: [Article]
    @State private var shown = false

    var body: some View {
        // The gap between the symbol and the words belongs to the button as well.
        Button { shown = true } label: {
            Label(articles.isEmpty ? "整理会议…" : "补充议题…", systemImage: "checklist").contentShape(Rectangle())
        }
            .font(.system(size: 12)).accessibilityIdentifier("meeting.collect")
            .sheet(isPresented: $shown) {
                if let jobs = workspace.jobs {
                    MeetingSheet(workspace: workspace, jobs: jobs, year: articles.first?.eventYear ?? "", name: articles.first.map { Meeting.Classification($0).name } ?? "")
                }
            }
    }
}

struct MeetingSummaryButton: View {
    let workspace: Workspace
    let articles: [Article]
    @State private var shown = false

    var body: some View {
        Button { shown = true } label: { Label("大会总结…", systemImage: "text.document").contentShape(Rectangle()) }
            .font(.system(size: 12)).accessibilityIdentifier("meeting.summarize")
            .sheet(isPresented: $shown) {
                if let jobs = workspace.jobs { MeetingSummarySheet(workspace: workspace, jobs: jobs, articles: articles) }
            }
    }
}

/// Links in, sessions out. The person chooses which ones to collect.
struct MeetingSheet: View {
    let workspace: Workspace
    let jobs: LibraryJobs
    /// Of the meeting on the shelf that gets more sessions.
    let year: String
    @State var name: String
    @State private var text = ""
    @State private var agenda = ""
    @State private var source: MeetingSource?
    @State private var origin: URL?
    @State private var rows = [String: FeedResult]()
    @State private var chosen = Set<String>()
    @State private var mode = EpisodeMode.subtitles
    @State private var failures = [String: String]()
    @State private var reading: Task<Void, Never>?
    @State private var progress = ""
    @State private var message = ""
    @Environment(\.dismiss) private var dismiss
    @Environment(ReaderPreferences.self) private var prefs

    private var target: ModelConnection? {
        mode != .link && jobs.episodeTarget.provider != .local ? jobs.episodeTarget : nil
    }
    private var title: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("整理会议").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if let source { list(source) } else { form }
            if !message.isEmpty { Text(message).foregroundStyle(Theme.gold).textSelection(.enabled) }
            footer
        }
        .padding(20).frame(width: 640, height: 600).background(Theme.paper).foregroundStyle(Theme.ink).tint(prefs.control)
        .buttonStyle(.automatic)
        .onDisappear { reading?.cancel() }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("会议名称，例如 示例大会 2026", text: $name).textFieldStyle(.roundedBorder).accessibilityIdentifier("meeting.name")
            Text("YouTube 播放列表或视频链接，可以粘贴带链接的整段记录").font(.callout)
            TextEditor(text: $text).font(.body).scrollContentBackground(.hidden).padding(6)
                .overlay { RoundedRectangle(cornerRadius: 6).stroke(Theme.field) }.accessibilityIdentifier("meeting.links")
            TextField("大会官网或议程地址（选填，可补充议程和封面颜色）", text: $agenda).textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("meeting.agenda")
            Text("预览只读取公开列表和网页。收录后可从官网或大会总结中标明的官网提取系列配色。").font(.caption).foregroundStyle(Theme.muted)
        }
    }

    private func list(_ source: MeetingSource) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button("‹ 修改链接") { self.source = nil }.buttonStyle(.link).disabled(jobs.busy)
                Spacer()
                Text("已选 \(chosen.count) / \(source.topics.count)").foregroundStyle(Theme.muted)
                Button("全选未收录") { chosen = Set(source.topics.map(\.id).filter(open)) }.disabled(jobs.busy)
                Button("全不选") { chosen = [] }.disabled(jobs.busy)
            }
            ForEach(source.problems, id: \.self) { Text(verbatim: $0).font(.callout).foregroundStyle(Theme.gold) }
            List(source.topics) { topic in
                Toggle(isOn: Binding { chosen.contains(topic.id) } set: { on in
                    if on { chosen.insert(topic.id) } else { chosen.remove(topic.id) }
                }) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: topic.title).lineLimit(2)
                        Text(verbatim: details(topic)).font(.caption).foregroundStyle(failures[topic.id] == nil ? Theme.muted : Theme.gold)
                    }
                }.disabled(jobs.busy || !open(topic.id)).padding(.vertical, 2)
            }.scrollContentBackground(.hidden).background(Theme.sidebar, in: .rect(cornerRadius: 8))
        }
    }

    private func open(_ id: String) -> Bool { rows[id]?.selectable == true }

    private func details(_ topic: MeetingTopic) -> String {
        if let failure = failures[topic.id] { return failure }
        let state = switch rows[topic.id]?.status { case .known, .stored: "已收录"; case .link: "已存链接"; case .pending: ""; case nil: "1.0 记为没有内容" }
        return [state, topic.place?.label ?? "", topic.place?.speaker ?? "", topic.seconds > 0 ? "\(max(1, topic.seconds / 60)) 分钟" : ""]
            .filter { !$0.isEmpty }.joined(separator: "　·　")
    }

    @ViewBuilder private var footer: some View {
        if source == nil {
            HStack {
                if reading != nil { ProgressView().controlSize(.small); Text(progress).foregroundStyle(Theme.muted) }
                Spacer()
                if let reading { Button("停止") { reading.cancel() } }
                Button("获取议题列表", action: read).buttonStyle(.borderedProminent).accessibilityIdentifier("meeting.read")
                    .disabled(reading != nil || title.isEmpty || jobs.busy || (text + agenda).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Picker("内容", selection: $mode) { ForEach(EpisodeMode.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                    .fixedSize().disabled(jobs.busy)
                if let target { Text(target.disclosure).font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true) }
                if mode == .fallback { Text("无字幕时下载音轨并在本机转写，每个视频最多 120 MiB。").font(.caption).foregroundStyle(Theme.muted) }
                HStack {
                    if jobs.busy { ProgressView().controlSize(.small) }
                    Text(verbatim: jobs.busy ? jobs.importProgress : jobs.importSummary).lineLimit(2).foregroundStyle(Theme.muted)
                    Spacer()
                    if jobs.busy { Button("停止") { jobs.task?.cancel() } }
                    else {
                        Button(target == nil ? "收录所选" : "发送并整理", action: collect).buttonStyle(.borderedProminent).disabled(chosen.isEmpty)
                            .accessibilityIdentifier("meeting.start")
                    }
                }
            }
        }
    }

    private func read() {
        message = ""
        failures = [:]
        jobs.importSummary = ""
        let links = MeetingSource.links(text), address = agenda.trimmingCharacters(in: .whitespacesAndNewlines)
        let page = address.isEmpty ? nil : URL(string: address)
        guard address.isEmpty || page.map(LocalTasks.valid) == true else { message = "议程地址须以 https:// 开头。"; return }
        guard let first = links.first ?? page else { message = "没有找到 YouTube 播放列表或视频链接。"; return }
        reading = Task {
            defer { reading = nil; progress = "" }
            do {
                var found = try await MeetingSource.read(links, progress: { progress = $0 })
                if let page {
                    progress = "正在读取议程"
                    do { try await found.arrange(page) } catch {
                        try Task.checkCancellation()
                        if found.topics.isEmpty { throw error }
                        found.problems.append(error.localizedDescription)
                    }
                }
                found.problems += MeetingSource.unread(text).map { $0 + " 不是能识别的 YouTube 视频或播放列表链接。" }
                try Task.checkCancellation()
                guard !found.topics.isEmpty else { throw LibraryWriter.Failure("没有找到可以收录的视频。") }
                origin = first
                source = found
                update()
                chosen = Set(found.topics.map(\.id).filter(open))
            } catch is CancellationError { message = "已停止读取。" } catch { message = error.localizedDescription }
        }
    }

    private func update() {
        guard let source, let origin, let library = workspace.local else { return }
        do { rows = try MeetingCollection.rows(source.topics, feed: .meeting(title, source: origin), library: library) } catch {
            rows = [:]
            message = error.localizedDescription
        }
    }

    private func collect() {
        guard let source, let origin else { return }
        failures = [:]
        jobs.collectMeeting(source.topics.filter { chosen.contains($0.id) }, name: title, year: year, source: origin, mode: mode, workspace: workspace,
                            approval: target, brand: source.brand) { problems, collected in
            failures = problems
            chosen.subtract(collected)
            update()
        }
    }
}

struct MeetingSummarySheet: View {
    let workspace: Workspace
    let jobs: LibraryJobs
    let name: String
    private let series: String, year: String
    private let topics: [MeetingSummary.Topic]
    private let missing: Int
    @State private var chosen: Set<String>
    @Environment(\.dismiss) private var dismiss
    @Environment(ReaderPreferences.self) private var prefs

    init(workspace: Workspace, jobs: LibraryJobs, articles: [Article]) {
        self.workspace = workspace
        self.jobs = jobs
        name = articles.first.map { Meeting.Classification($0).name } ?? "会议"
        series = articles.first?.seriesName ?? ""
        year = articles.first?.eventYear ?? ""
        let sessions = articles.filter { !MeetingSummary.isSummary($0) }
            .sorted { (workspace.catalog.order[$0.id] ?? .max) < (workspace.catalog.order[$1.id] ?? .max) }
        topics = sessions.compactMap(MeetingSummary.topic)
        missing = sessions.count - topics.count
        _chosen = State(initialValue: Set(topics.map(\.id)))
    }

    var body: some View {
        let target = jobs.meetingTarget, room = MeetingSummary.room(target)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("大会总结").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("全选") { chosen = Set(topics.map(\.id)) }.disabled(jobs.busy)
                Button("全不选") { chosen = [] }.disabled(jobs.busy)
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text(verbatim: name).foregroundStyle(Theme.muted)
            List(topics) { topic in
                Toggle(isOn: Binding { chosen.contains(topic.id) } set: { on in
                    if on { chosen.insert(topic.id) } else { chosen.remove(topic.id) }
                }) { Text(verbatim: topic.title).lineLimit(2) }.disabled(jobs.busy)
            }.scrollContentBackground(.hidden).background(Theme.sidebar, in: .rect(cornerRadius: 8))
            if missing > 0 { Text("\(missing) 个议题还没有小结，没有列出。").font(.callout).foregroundStyle(Theme.muted) }
            Text(target.provider == .local
                ? "用本机的 \(target.description) 生成，会问两次。"
                : "将所选议题的标题和小结节选发送至 \(target.description)，会问两次，可能产生费用。不会发送文字记录和音视频。")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            if chosen.count > room.topics { Text("当前模型一次最多总结 \(room.topics) 个议题，请少选一些。").foregroundStyle(Theme.gold) }
            HStack {
                if jobs.busy { ProgressView().controlSize(.small) }
                Text(verbatim: jobs.busy ? jobs.importProgress : jobs.importSummary).lineLimit(3).foregroundStyle(Theme.muted)
                Spacer()
                if jobs.busy { Button("停止") { jobs.task?.cancel() } }
                else {
                    Button(target.provider == .local ? "生成" : "发送并生成") {
                        jobs.summarizeMeeting(.init(name: name, topics: topics.filter { chosen.contains($0.id) }, series: series, year: year), workspace: workspace,
                                              approval: target.provider == .local ? nil : target, done: { saved in if saved { dismiss() } })
                    }
                    .buttonStyle(.borderedProminent).disabled(chosen.count < 2 || chosen.count > room.topics)
                    .accessibilityIdentifier("meeting.summary.start")
                }
            }
        }
        .padding(20).frame(width: 600, height: 560).background(Theme.paper).foregroundStyle(Theme.ink).tint(prefs.control)
        .buttonStyle(.automatic)
        .onAppear { jobs.importSummary = "" }
    }
}
