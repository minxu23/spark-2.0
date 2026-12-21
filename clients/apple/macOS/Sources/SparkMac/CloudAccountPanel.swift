import SwiftUI
import UniformTypeIdentifiers

struct CloudAccountState: Decodable, Sendable {
    let deletionState: String
    let deletionDueAt: Int
}

struct CloudArchive: Decodable, Sendable {
    let zipBase64: String
    let documents, programs: Int
    func validated() throws -> Data {
        guard (0...1000).contains(documents), (0...(1000-documents)).contains(programs),
              zipBase64.utf8.count <= 11_184_812, let data = Data(base64Encoded: zipBase64),
              data.count <= 8 * 1024 * 1024, data.count >= 22,
              data.starts(with: documents + programs == 0 ? [80,75,5,6] : [80,75,3,4])
            else { throw ServiceConnection.Failure(code: 400) }
        try verifyEntries(data)
        return data
    }
}

struct CloudAccountPanel: View {
    let link: ServiceLink
    @State private var status: CloudAccountState?
    @State private var busy = false
    @State private var confirming = false
    @State private var credential = ""
    @State private var feedback = ""
    @State private var work: Task<Void,Never>?

    var body: some View {
        ProfilePanelFrame(title: "导出与注销", id: "profile.closing.title") {
            Text(link.label).foregroundStyle(Theme.muted)
            if let status {
                if status.deletionState == "active" {
                    Text("导出个人资料").font(.headline)
                    Text("包含本人未归档的 Markdown 正文和已完成节目的小结、文稿与要点。附件、音视频、原始字幕、私人批注和他人分享的资料不在包内。最多 1,000 份，合计 8 MiB。")
                    Button("保存 ZIP…") { start { try await export() } }
                    Divider()
                    Text("申请注销").font(.headline)
                    Text("申请后立即停止账号业务并取消未完成任务。30 天内可撤回，已取消的任务不会自动重跑。到期后冻结账号，后续由管理员处理，不自动清除数据。")
                    if confirming {
                        SecureField("重新输入此账号的主凭据", text: $credential)
                        HStack {
                            Button("取消") { credential = ""; confirming = false }
                            Button("确认申请注销", role: .destructive) {
                                let value = credential
                                credential = ""
                                confirming = false
                                start {
                                    statusUpdate(try await link.api.requestClosure(reentered: value))
                                }
                            }.disabled(credential.isEmpty)
                        }
                    } else {
                        Button("申请注销…") { confirming = true }
                    }
                } else if status.deletionState == "pending" {
                    let date = Date(timeIntervalSince1970: Double(status.deletionDueAt))
                    Text("注销等待中 · 可在 \(date.formatted()) 前撤回。")
                    Button("撤回注销申请") {
                        start { statusUpdate(try await link.api.call("account_delete_cancel")) }
                    }
                } else {
                    Text("账号已冻结，请联系管理员。")
                }
            }
            if busy { ProgressView().controlSize(.small) }
            if !feedback.isEmpty { Text(feedback).foregroundStyle(Theme.muted) }
            Button("刷新状态") { refresh() }
        }
        .frame(width: 490).fixedSize(horizontal: false, vertical: true)
        .disabled(busy).onAppear { refresh() }
        .onDisappear { work?.cancel(); credential = "" }
    }

    private func statusUpdate(_ value: CloudAccountState) {
        status = value
        credential = ""
        confirming = false
    }

    private func refresh() {
        start {
            let info = try await link.api.capabilities()
            guard info.canManageAccount, info.workspace == link.info.workspace,
                  info.member == link.info.member, let state = info.deletionState,
                  let due = info.deletionDueAt else { throw ServiceConnection.Failure(code: 403) }
            statusUpdate(.init(deletionState: state, deletionDueAt: due))
        }
    }

    private func start(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        feedback = ""
        work = Task { @MainActor in
            defer { busy = false }
            do { try await operation() }
            catch {
                status = nil
                credential = ""
                confirming = false
                feedback = "操作未确认，请刷新状态。 " + error.localizedDescription
            }
        }
    }

    private func export() async throws {
        let save = NSSavePanel()
        save.allowedContentTypes = [.zip]
        save.nameFieldStringValue = "Spark 个人资料.zip"
        guard await save.begin() == .OK, let url = save.url else { return }
        try Task.checkCancellation()
        let archive: CloudArchive = try await link.api.call("account_export")
        let bytes = try archive.validated()
        try Task.checkCancellation()
        try bytes.write(to: url, options: .withoutOverwriting)
        feedback = "已保存 \(archive.documents) 篇资料和 \(archive.programs) 期节目。"
    }
}
