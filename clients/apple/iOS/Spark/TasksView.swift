import SparkCore
import SparkMobile
import SwiftUI

/// Tasks as the service reports them, with the actions it allows right now.
struct TasksView: View {
    let connection: Connection
    @Environment(\.horizontalSizeClass) private var width
    @State private var group = Group.all
    @State private var opened: ReaderPage?
    @State private var acting: String?
    @State private var failure: (task: String, text: String)?
    @State private var cancelling: TaskItem?
    @State private var retrying: TaskItem?

    private enum Group: String, CaseIterable {
        case all = "全部", active = "进行中", failed = "失败", done = "已完成"

        func contains(_ task: TaskItem) -> Bool {
            switch self {
            case .all: true
            case .active: ["queued", "running", "paused", "pausing", "cancelling"].contains(task.state)
            case .failed: ["failed", "cancelled"].contains(task.state)
            case .done: task.state == "done"
            }
        }
    }

    var body: some View {
        let tasks = connection.tasks, shown = tasks.value?.filter(group.contains) ?? []
        List {
            Chips(choices: Group.allCases.map { ($0.rawValue, $0) }, chosen: [group]) { group = $0 }.plainRow()
            if let problem = tasks.problem {
                Note(text: problem, action: ("重试", { Task { await tasks.load() } })).plainRow()
            }
            if tasks.value != nil, shown.isEmpty { Note(text: group == .all ? "还没有任务。" : "没有\(group.rawValue)的任务。").plainRow() }
            // The task may have left this list because of what happened to it.
            if let failure, !shown.contains(where: { $0.id == failure.task }) { Note(text: failure.text).plainRow() }
            ForEach(shown) { task in
                VStack(alignment: .leading, spacing: 0) {
                    if task.canRead {
                        Button { opened = connection.page(kind: .job, id: task.id, title: task.name, updated: task.updated ?? task.created) } label: { row(task) }
                            .buttonStyle(.plain)
                    } else {
                        row(task)
                    }
                    actions(task)
                    if let failure, failure.task == task.id { Note(text: failure.text).padding(.top, 6) }
                }
                .itemRow(task.id, selected: false)
            }
            if connection.info.episode {
                Text("连接时，24 小时内还能提交 \(connection.info.remaining) 次。重试也算一次。")
                    .font(.meta).foregroundStyle(Color.tone(.muted)).plainRow()
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color.tone(.paper).ignoresSafeArea())
        .overlay { if tasks.loading, tasks.value == nil { ProgressView("正在读取…") } }
        .refreshable { await tasks.load() }
        .task { await tasks.load() }
        .navigationTitle("任务中心")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("取消这个任务？", isPresented: Binding(get: { cancelling != nil }, set: { if !$0 { cancelling = nil } }), titleVisibility: .visible,
                            presenting: cancelling) { task in
            Button("取消任务", role: .destructive) { act(.cancel, task) }
            Button("继续处理", role: .cancel) {}
        } message: { task in
            Text(verbatim: task.name)
        }
        // This phone does not learn what a task may cost, and an older service still uses the model of the first try.
        .confirmationDialog("重试这个任务？", isPresented: Binding(get: { retrying != nil }, set: { if !$0 { retrying = nil } }), titleVisibility: .visible,
                            presenting: retrying) { task in
            Button("重试") { act(.retry, task) }
            Button("先不重试", role: .cancel) {}
        } message: { task in
            Text(verbatim: "「\(task.name)」\n如果提交时选了你自己的模型，重试可能再次调用它，费用由你的模型账号支付。")
        }
        .navigationDestination(item: $opened) { ReaderView(page: $0).toolbar(width == .compact ? .hidden : .automatic, for: .tabBar) }
    }

    @ViewBuilder private func actions(_ task: TaskItem) -> some View {
        let actions = connection.actions(on: task)
        if !actions.isEmpty {
            HStack(spacing: 24) {
                ForEach(actions, id: \.self) { action in
                    Button(action.title) {
                        switch action {
                        case .cancel: cancelling = task
                        case .retry: retrying = task
                        default: act(action, task)
                        }
                    }
                        .buttonStyle(RoomyButton())
                        .accessibilityLabel(action.title + "，" + task.name)
                }
                if acting == task.id { ProgressView() }
            }
            .font(.callout).disabled(acting != nil)
        }
    }

    private func act(_ action: WritingClient.TaskAction, _ task: TaskItem) {
        guard acting == nil else { return }
        (acting, failure) = (task.id, nil)
        Task {
            failure = await connection.act(action, on: task).map { (task.id, $0) }
            acting = nil
        }
    }

    private func row(_ task: TaskItem) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(verbatim: task.name).font(.rowTitle).foregroundStyle(Color.tone(.ink))
            Text(task.status(on: connection.service.title)).font(.meta).foregroundStyle(Color.tone(task.state == "failed" ? .warm : .muted))
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

private extension WritingClient.TaskAction {
    var title: String { switch self { case .pause: "暂停"; case .resume: "继续"; case .cancel: "取消"; case .retry: "重试" } }
}

private extension TaskItem {
    var name: String { title.flatMap { $0.isEmpty ? nil : $0 } ?? video.map { "YouTube 节目 " + $0 } ?? "节目" }

    func status(on service: String) -> String {
        switch state {
        case "queued": execution?.waitReason == "worker_disabled" ? "排队中 · \(service) 没有开启节目处理" : "排队中 · 等 \(service) 处理"
        case "running": (stage == "summarize" ? "正在整理小结" : "正在取得文稿") + " · 在 \(service) 上运行"
        case "pausing": "正在暂停"
        case "paused": "已暂停"
        case "cancelling": "正在取消"
        case "cancelled": "已取消"
        case "done": canRead ? "已完成 · 点开阅读" : "已完成 · 没有可读的文稿"
        case "failed": failure
        default: "状态未知，请更新 Spark"
        }
    }

    private var failure: String {
        switch execution?.waitReason {
        case "youtube_access": "YouTube 拒绝访问，可能需要登录验证。"
        case "youtube_limited": "YouTube 暂时限流，请稍后重试。"
        case "captions_pending": "近期发布，字幕可能还在生成。"
        case "captions_incomplete": "字幕或转写没有覆盖完整节目。"
        case "no_captions": "没有找到字幕。可以在 Mac 上用本机转写。"
        case "model_unavailable": "文稿已保留，小结模型暂时不可用。"
        case "worker_disabled": "失败，服务现在没有开启节目处理。"
        case "quota_exhausted": "失败，今天的提交次数已用完。"
        default: "处理失败，可以重试。"
        }
    }
}
