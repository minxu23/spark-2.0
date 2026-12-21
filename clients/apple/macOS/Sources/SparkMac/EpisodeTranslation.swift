import SwiftUI

struct EpisodeTranslation: View {
    let job: LibraryJobs
    let row: FeedResult
    @Environment(\.dismiss) private var dismiss
    @State private var confirmClose = false
    @State private var pending: ModelConnection?
    @State private var fingerprint = ""
    @State private var confirmSend = false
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
            Text("翻译模型 · \(job.target(.translation).description)。保留原文与已有发言人标记，逐段保存至本机，可跨启动续做。")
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
                    Button(pairs.isEmpty ? "开始翻译" : "继续翻译") {
                        let target = job.target(.translation)
                        if target.provider == .local { translation.translate(job,row) }
                        else if job.service.permits(job.service.location),
                                let raw = try? LibraryWriter.latest(job.service.location,path:row.path) {
                            pending = target
                            fingerprint = LibraryWriter.hash(raw)
                            confirmSend = true
                        } else { translation.message = "无法读取原稿。" }
                    }.disabled(job.busy || (matches && translation.complete))
                }
            }
        }.padding(24).frame(width: 640, height: 520).background(Theme.paper)
            .task(id: row.path + "/" + job.target(.translation).description) { translation.translate(job,row,restoreOnly:true) }
            .interactiveDismissDisabled(running && matches)
            .confirmationDialog("发送文稿进行翻译？",isPresented:$confirmSend,titleVisibility:.visible) {
                Button("发送并翻译") {
                    translation.translate(job,row,approval:pending,fingerprint:fingerprint)
                }
                Button("取消",role:.cancel) {}
            } message: {
                Text("仅将通过原始字幕校验的整理稿分批发送至 " + (pending?.description ?? "") + "，可能产生费用。")
            }
            .confirmationDialog("正在翻译",isPresented:$confirmClose) {
                Button("继续运行并关闭窗口") { dismiss() }
                Button("暂停并关闭窗口") { translation.stop(); dismiss() }
                Button("返回",role:.cancel) {}
            }
    }


}

extension LocalLibrary {
    func canTranslate(_ row: FeedResult) -> Bool {
        guard let original = records[row.path]?.article.originals[row.path] else { return false }
        return original.contains("\n## 整理稿\n") && !original.contains("\n" + PodcastEdition.versionLine + "\n")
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
    func translate(_ job: LibraryJobs, _ row: FeedResult, restoreOnly:Bool = false,
                   approval: ModelConnection? = nil, fingerprint: String? = nil) {
        guard !running, !job.busy else {return}
        let target = job.target(.translation)
        let local = target.provider == .local
        guard restoreOnly || (local ? approval == nil : approval == target) else {
            message = "翻译模型已变化，请重新确认。"
            return
        }
        let model = target.model
        complete = false
        pairs = []
        path = row.path
        guard !model.isEmpty else { message = "请先选择翻译模型。"; return }
        running = true
        message = "正在翻译…"
        work = Task { [self] in
            defer { running = false; work = nil }
            do {
                let lease = job.service
                guard lease.permits(lease.location) else { throw LibraryIssue.changed }
                let original = try LibraryWriter.latest(lease.location, path: row.path)
                if !restoreOnly && !local {
                    guard fingerprint == LibraryWriter.hash(original) else { throw LibraryIssue.changed }
                }
                let check: @MainActor @Sendable () throws -> Void = {
                    try Task.checkCancellation()
                    guard job.target(.translation) == target, lease.permits(lease.location),
                          try LibraryWriter.latest(lease.location,path:row.path).utf8.elementsEqual(original.utf8)
                    else { throw LibraryIssue.changed }
                }
                try check()
                guard let start = original.range(of: "\n## 整理稿\n") else { throw LibraryIssue.noReadableFiles }
                let body = String(original[start.upperBound...])
                if !restoreOnly && !local { try EpisodeNotes.verifyCloudTranslation(original) }
                let notes = EpisodeNotes(body)
                let store = job.translationRoot.map {
                    TranslationStore(root:$0,location:lease.location,path:row.path,model:local ? model : "cloud/" + target.description,notes:notes)
                }
                if let store {
                    let restored = try await Task.detached { try store.restore() }.value
                    try Task.checkCancellation()
                    try check()
                    pairs = restored
                    complete = !pairs.isEmpty && pairs.count == store.parts.count
                }
                if restoreOnly || complete {
                    message = pairs.isEmpty ? "" : "已恢复 "+String(pairs.count)+" 段"
                    return
                }
                let checkpoint: @MainActor @Sendable (TranslatedTurn) throws -> Void = { [self] pair in
                    try check()
                    try store?.save(pair)
                    pairs.append(pair)
                }
                let output: [TranslatedTurn]
                if local {
                    output = try await notes.localTranslation(model:model,resume:pairs,checkpoint:checkpoint)
                } else {
                    output = try await notes.cloudTranslation(target:target,approval:approval,resume:pairs,
                                                               check:check,checkpoint:checkpoint)
                }
                try check()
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

extension EpisodeNotes {
    static func verifyCloudTranslation(_ markdown: String) throws {
        guard markdown.hasPrefix("---\n"), let end = markdown.range(of:"\n---\n"),
              let start = markdown.range(of:"\n## 整理稿\n"), end.upperBound <= start.lowerBound
        else { throw LibraryIssue.changed }
        let header = markdown[..<end.lowerBound].components(separatedBy:"\n")
        let hashes = header.filter { $0.hasPrefix("spark_transcript_sha256:") }
        let text = markdown[start.upperBound...].trimmingCharacters(in:.newlines)
        guard !text.isEmpty, hashes == ["spark_transcript_sha256: " + LibraryWriter.hash(text)] else {
            throw LibraryWriter.Failure("原稿已编辑或缺少字幕校验记录，请使用本机翻译。")
        }
    }

    func cloudTranslation(target: ModelConnection, approval: ModelConnection?, resume: [TranslatedTurn],
                          check: @MainActor @Sendable () throws -> Void,
                          checkpoint: @MainActor @Sendable (TranslatedTurn) throws -> Void) async throws -> [TranslatedTurn] {
        try await translated(resume:resume,checkpoint:{ try await checkpoint($0) }) { part in
            try await ContentProcessing.cloudText(target,approval:approval,
                instruction:"逐句译为简体中文，保留发言人、数字和专名，不要概括。",part:part,check:check)
        }
    }
}
