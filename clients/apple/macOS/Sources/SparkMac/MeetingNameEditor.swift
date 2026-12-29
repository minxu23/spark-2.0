import SwiftUI

struct MeetingSelection: Identifiable {
    let id: String
}

struct MeetingNameEditor: View {
    let ws: Workspace
    let item: Article
    @Environment(\.dismiss) private var dismiss
    @State private var draft: String
    @State private var suggestion = ""
    @State private var errorText = ""
    @State private var request: Task<Void, Never>?

    init(ws: Workspace, item: Article) {
        self.ws = ws
        self.item = item
        _draft = State(initialValue: ws.catalog.meetingNames[item.seriesName] ?? "")
    }

    var body: some View {
        let name = item.seriesName
        let automatic = MeetingCoverName.automatic(name)
        let value = MeetingCoverName.clean(draft)
        let preview = value.isEmpty ? automatic : MeetingCoverName.fit(value)
        VStack(alignment: .leading, spacing: 18) {
            Text("编辑封面名称").font(.title2.bold())
            HStack(alignment: .top, spacing: 22) {
                MeetingCover(item: item, title: preview ?? automatic, permanent: true, catalog: ws.catalog)
                    .frame(width: 132, height: 132)
                VStack(alignment: .leading, spacing: 10) {
                    Text(verbatim: name).font(.headline).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    TextField("自动排版", text: $draft, prompt: Text(automatic.singleLine))
                        .textFieldStyle(.roundedBorder).accessibilityLabel("封面简称")
                    if preview == nil {
                        Text("名称排不进两行，请缩短。预览暂用自动排版。").foregroundStyle(.red)
                    } else {
                        Text("同系列各届共用，完整会名保持不变。").foregroundStyle(Theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Button("恢复自动排版") { draft = ""; suggestion = "" }.buttonStyle(.link)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            if let jobs = ws.jobs, let local = ws.local, !jobs.meetingTarget.model.isEmpty {
                let target = jobs.meetingTarget
                let cloud = target.provider != .local
                VStack(alignment: .leading, spacing: 9) {
                    Text(cloud ? "仅将上方完整会名发送至 \(target.description)，可能产生费用。" :
                            "仅用本机模型 \(target.description) 处理会名。")
                        .font(.callout).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button(cloud ? "发送会名并建议简称" : "用模型建议简称") {
                            guard target == jobs.meetingTarget, ws.jobs === jobs,
                                  jobs.accepts(local.location), !jobs.busy else { return }
                            suggestion = ""
                            errorText = ""
                            request = Task {
                                defer { request = nil }
                                do {
                                    let result = try await MeetingCoverName.suggest(name, target: target)
                                    try Task.checkCancellation()
                                    guard ws.jobs === jobs, target == jobs.meetingTarget,
                                          jobs.accepts(local.location) else { throw LibraryIssue.changed }
                                    suggestion = result
                                } catch {
                                    if !Task.isCancelled { errorText = "未取得合适的简称，可手动填写或重试。" }
                                }
                            }
                        }.disabled(jobs.busy || request != nil)
                        if request != nil { ProgressView().controlSize(.small) }
                        if !suggestion.isEmpty {
                            Text(suggestion).bold()
                            Button("采用") { draft = suggestion; suggestion = "" }
                        }
                    }
                    if !errorText.isEmpty { Text(errorText).foregroundStyle(Theme.muted) }
                }
            } else {
                Text("配置「深度研究与报告」模型后可获取简称建议。").font(.callout).foregroundStyle(Theme.muted)
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    ws.catalog.setMeetingName(value, for: name)
                    dismiss()
                }.keyboardShortcut(.defaultAction).disabled(preview == nil)
            }
        }
        .padding(24).frame(width: 550).background(Theme.paper).foregroundStyle(Theme.ink)
        .buttonStyle(.automatic)
        .onDisappear { request?.cancel() }
    }
}
