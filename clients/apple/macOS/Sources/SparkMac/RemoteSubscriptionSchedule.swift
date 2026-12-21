import SwiftUI

struct RemoteScheduleDraft: Identifiable, Equatable {
    let id: String
    let revision: Int
    var interval: Int
    var autoCollect: Bool

    static let intervals = [0, 60, 360, 1440]
    static let intervalLabels = [0: "仅手动", 60: "每小时", 360: "每 6 小时", 1440: "每天"]

    init?(_ source: RemoteSubscription.Source) {
        guard source.isFormal, let revision = source.automationRevision,
              let interval = source.interval, Self.intervals.contains(interval),
              let autoCollect = source.autoCollect else { return nil }
        id = source.id
        self.revision = revision
        self.interval = interval
        self.autoCollect = autoCollect
    }
}

extension ServiceConnection {
    func scheduleSubscription(_ draft: RemoteScheduleDraft, source: RemoteSubscription.Source,
                              confirmed: Bool) async throws -> RemoteSubscription {
        guard source.isFormal, draft.id == source.id, draft.revision == source.automationRevision,
              RemoteScheduleDraft.intervals.contains(draft.interval),
              !draft.autoCollect || (draft.interval > 0 && source.kind == "podcast"
                  && (source.autoCollect == true || confirmed)) else { throw Failure(code: 400) }
        return try await call("subscription_schedule", [
            "ids": [draft.id], "revisions": [draft.revision], "interval": draft.interval,
            "autoCollect": draft.autoCollect,
        ])
    }
}

struct RemoteScheduleEditor: View {
    let source: RemoteSubscription.Source
    let workerAvailable: Bool
    @State var draft: RemoteScheduleDraft
    let save: (RemoteScheduleDraft, Bool) -> Void
    @State private var confirming = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(source.name).font(.headline).fixedSize(horizontal: false, vertical: true)
            Picker("检查频率", selection: $draft.interval) {
                ForEach(RemoteScheduleDraft.intervals, id: \.self) { interval in
                    Text(RemoteScheduleDraft.intervalLabels[interval] ?? "").tag(interval)
                }
            }.secondaryPicker()
            if source.kind == "podcast", draft.interval > 0 {
                Toggle("自动加工未来新增视频", isOn: $draft.autoCollect)
                    .disabled(!workerAvailable && !draft.autoCollect)
                Text(workerAvailable ? "只取字幕，不使用音轨。" : "当前服务未开放自动加工。")
                    .font(.caption).foregroundStyle(Theme.muted)
            }
            if draft.interval > 0 && !draft.autoCollect {
                Text("自动检查发现的新内容会保留待选。").font(.caption).foregroundStyle(Theme.muted)
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    if draft.autoCollect && source.autoCollect != true { confirming = true }
                    else { save(draft, false) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(draft.autoCollect && !workerAvailable)
            }
        }
        .padding(20)
        .frame(width: 340)
        .background(Theme.paper)
        .foregroundStyle(Theme.ink)
        .tint(PaletteSelection.app.value.controlColor)
        .onChange(of: draft.interval) {
            if draft.interval == 0 { draft.autoCollect = false }
        }
        .alert("开启播客自动加工？", isPresented: $confirming) {
            Button("确认开启") { save(draft, true) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("仅加工之后新发现的播客视频。只取字幕，不使用音轨，处理可能消耗远端额度。")
        }
    }
}

struct RemoteScheduleStatus: View {
    let source: RemoteSubscription.Source

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let interval = source.interval, let label = RemoteScheduleDraft.intervalLabels[interval] {
                Text(interval > 0 ? label + (source.autoCollect == true ? " · 字幕自动加工" : " · 发现后待选") : label)
                if interval > 0 {
                    if let next = source.nextCheck, next > 0 {
                        Text("下次检查 \(Date(timeIntervalSince1970: Double(next)), format: .dateTime)")
                    } else { Text("下次检查尚未排定") }
                }
            }
            DisclosureGroup("最近运行记录 · " + status) {
                if source.checked > 0 {
                    Text("上次检查 \(Date(timeIntervalSince1970: Double(source.checked)), format: .dateTime)")
                }
                if let queued = source.lastQueued, queued > 0 { Text("最近入队 \(queued) 项") }
                if !source.error.isEmpty { Text(verbatim: source.error).foregroundStyle(Theme.gold) }
            }
        }
        .font(.caption)
        .foregroundStyle(Theme.muted)
    }

    private var status: String {
        switch source.lastRun {
        case "checked": "已检查"
        case "failed": "失败"
        case "queued": "已入队"
        case "quota": "额度不足"
        case "disabled": "已停用"
        case "", nil: "暂无记录"
        default: "未知状态"
        }
    }
}
