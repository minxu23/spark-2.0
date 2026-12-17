import SwiftUI

struct EpisodeTranslation: View {
    let job: LibraryJobs
    let row: FeedResult
    @Environment(\.dismiss) private var dismiss
    @State private var confirmClose = false
    private var translation: TranslationTask { job.translation }
    private var running: Bool { translation.running }
    private var matches: Bool { translation.path == row.path }
    private var pairs: [TranslatedTurn] { matches ? translation.pairs : [] }
    private var message: String { matches ? translation.message : (running ? "其他节目正在翻译" : "") }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(row.title).font(.headline).lineLimit(1)
                Spacer()
                Button("关闭") { if running && matches { confirmClose = true } else { dismiss() } }.keyboardShortcut(.cancelAction)
            }
            Text("仅使用本机已安装的模型。保留原文与已有发言人标记，逐段保存至本机，可跨启动续做。")
                .foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(pairs) { pair in
                        Text(pair.original).foregroundStyle(.secondary)
                        Text(pair.translation)
                        Divider()
                    }
                }.textSelection(.enabled)
            }
            HStack {
                Text(message).font(.callout)
                Spacer()
                if running {
                    Button("暂停") { translation.stop() }.disabled(!matches)
                } else {
                    Button(pairs.isEmpty ? "本机翻译" : "继续翻译") { translation.translate(job,row) }.disabled(job.busy || (matches && translation.complete))
                }
            }
        }.padding(24).frame(width: 640, height: 520).background(Theme.paper)
            .task(id: row.path) { translation.translate(job,row,restoreOnly:true) }
            .interactiveDismissDisabled(running && matches)
            .confirmationDialog("本机正在翻译",isPresented:$confirmClose) {
                Button("继续运行并关闭窗口") { dismiss() }
                Button("暂停并关闭窗口") { translation.stop(); dismiss() }
                Button("返回",role:.cancel) {}
            }
    }


}

extension LocalLibrary {
    func canTranslate(_ row: FeedResult) -> Bool {
        records[row.path]?.article.originals[row.path]?.contains("\n## 整理稿\n") == true
    }
}

@MainActor @Observable final class TranslationTask {
    var path = ""
    var pairs = [TranslatedTurn]()
    var message = ""
    var running = false
    var complete = false
    private var work: Task<Void, Never>?
    func stop() { work?.cancel() }
    func waitForStop() async { await work?.value }
    func translate(_ job: LibraryJobs, _ row: FeedResult, restoreOnly:Bool = false) {
        guard !running, !job.busy else {return}
        let model = job.episodeModel
        complete = false
        pairs = []
        path = row.path
        guard !model.isEmpty else { message = "请先选择本机摘要模型。"; return }
        running = true
        message = "正在翻译…"
        work = Task { [self] in
            defer { running = false; work = nil }
            do {
                let lease = job.service
                guard lease.permits(lease.location) else { throw LibraryIssue.changed }
                let original = try LibraryWriter.latest(lease.location, path: row.path)
                guard let start = original.range(of: "\n## 整理稿\n") else { throw LibraryIssue.noReadableFiles }
                let notes = EpisodeNotes(String(original[start.upperBound...]))
                let store = job.translationRoot.map {
                    TranslationStore(root:$0,location:lease.location,path:row.path,model:model,notes:notes)
                }
                if let store {
                    let restored = try await Task.detached { try store.restore() }.value
                    try Task.checkCancellation()
                    guard lease.permits(lease.location), try LibraryWriter.latest(lease.location,path:row.path) == original else {throw LibraryIssue.changed}
                    pairs = restored
                    complete = !pairs.isEmpty && pairs.count == store.parts.count
                }
                if restoreOnly || complete {
                    message = pairs.isEmpty ? "" : "已恢复 "+String(pairs.count)+" 段"
                    return
                }
                let output = try await notes.localTranslation(model: model, resume: pairs) { [self] pair in
                    try Task.checkCancellation()
                    guard lease.permits(lease.location) else {throw LibraryIssue.changed}
                    try store?.save(pair)
                    pairs.append(pair)
                }
                try Task.checkCancellation()
                guard lease.permits(lease.location),
                      try LibraryWriter.latest(lease.location, path: row.path) == original else { throw LibraryIssue.changed }
                pairs = output
                complete = true
                message = "已翻译 \(pairs.count) 段"
            } catch {
                if error is LibraryIssue { pairs = []; complete = false }
                message = Task.isCancelled ? "已暂停" : error.localizedDescription
            }
        }
    }
}
