import SparkCore
import SparkMobile
import SwiftUI

/// Tasks as the service reports them. This version starts, stops and repeats nothing.
struct TasksView: View {
    let connection: Connection
    @Environment(\.horizontalSizeClass) private var width
    @State private var group = Group.all
    @State private var opened: ReaderPage?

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
            ForEach(shown) { task in
                if task.canRead {
                    Button { opened = connection.page(kind: .job, id: task.id, title: task.name, updated: task.updated ?? task.created) } label: { row(task) }
                        .itemRow(task.id, selected: false)
                } else {
                    row(task).itemRow(task.id, selected: false)
                }
            }
            if connection.info.episode {
                Text("连接时，24 小时内还能提交 \(connection.info.remaining) 次。处理、暂停和重试请在电脑上操作。")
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
        .navigationDestination(item: $opened) { ReaderView(page: $0).toolbar(width == .compact ? .hidden : .automatic, for: .tabBar) }
    }

    private func row(_ task: TaskItem) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(verbatim: task.name).font(.rowTitle).foregroundStyle(Color.tone(.ink))
            Text(task.status(on: connection.service.title)).font(.meta).foregroundStyle(Color.tone(task.state == "failed" ? .warm : .muted))
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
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
        default: "处理失败，请在电脑上查看。"
        }
    }
}
