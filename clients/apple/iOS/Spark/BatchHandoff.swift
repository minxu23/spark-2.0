import SparkMobile
import SwiftUI

/// A large batch that is about to be handed over.
struct BatchRequest: Identifiable {
    let id = UUID()
    let items: [BatchTask.Item]
    let action: BatchTask.Action
    /// Those whose address is none or a key, which stay here.
    let unable: Int
    /// The articles of this device that the items stand for.
    var articles = [String]()
}

/// A Duo is a phone here, whatever room it has.
@MainActor var batchDevice: BatchLimit.Device { UIDevice.current.userInterfaceIdiom == .pad ? .pad : .phone }

extension View {
    func batchHandoff(_ request: Binding<BatchRequest?>, handed: @escaping (String) -> Void = { _ in }) -> some View {
        sheet(item: request) { BatchHandoffSheet(request: $0, handed: handed).presentationDetents([.medium, .large]) }
    }
}

/// Says where a large batch is done and with which model, before anything leaves this device.
private struct BatchHandoffSheet: View {
    let request: BatchRequest
    let handed: (String) -> Void
    @Environment(MobileSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var seen: (conditions: BatchTask.Conditions, isCurrent: Bool)?
    @State private var isAsking = true
    @State private var problem: String?

    private var mac: MacSync? { session.mac.flatMap { $0.isPaired ? $0 : nil } }
    private var processes: Bool { request.action == .process }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(simplified: "已选 \(request.items.count + request.unable) 项。一次超过 \(BatchLimit.own(batchDevice)) 项，这台设备不自己做。")
                    if request.unable > 0 { Text(simplified: "其中 \(request.unable) 项没有可以交出的网址，不包括在内。") }
                }
                if let mac {
                    Section("处理位置") {
                        Text(simplified: "Mac「\(mac.name.isEmpty ? "我的 Mac" : mac.name)」")
                        if processes { models }
                        if isAsking { ProgressView() }
                        else if seen?.isCurrent != true { Text(simplified: mac.batches.problem ?? offline).foregroundStyle(Color.tone(.muted)) }
                    }
                    Section {
                        Button(processes ? "交给 Mac 收录并整理" : "交给 Mac 收录") { hand(mac) }
                            .disabled(isAsking || request.items.isEmpty || processes && seen?.conditions.canSummarize == false)
                    } footer: { FormWords("完成后结果随资料库同步回来。进度在「我的 → Mac」里看。") }
                } else {
                    Section { Text("还没有配对可以交的电脑。请先到「我的 → Mac」扫码配对，再回来选。") }
                }
                if let problem { Section { Text(simplified: problem).foregroundStyle(Color.tone(.warm)) } }
            }
            .navigationTitle("交给别处处理")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
        .task {
            seen = await mac?.batchConditions()
            isAsking = false
        }
    }

    private var offline: String {
        seen == nil ? "现在连不上 Mac，也还没看过它用哪个模型。先存下，连上后请再确认一次。"
            : "现在连不上 Mac，以上是上次看到的。连上后模型一致才会自动交出。"
    }

    @ViewBuilder private var models: some View {
        if let conditions = seen?.conditions {
            if conditions.canSummarize {
                LabeledContent("节目整理模型", value: conditions.episodeModel)
                LabeledContent("文章整理模型", value: conditions.articleModel)
                Text("文字会发给上面的模型，云端模型可能产生费用。纯声音的节目只收录，不整理。").foregroundStyle(Color.tone(.muted))
            } else {
                Text("Mac 上还没有填写整理模型。请在 Mac 的「我的 → 助手与模型」填写后再交。")
            }
        }
    }

    private func hand(_ mac: MacSync) {
        do {
            try mac.handToMac(request.items, request.action, seeing: seen?.conditions, of: request.articles)
        } catch {
            problem = "没有存下，请检查储存空间后重试。"
            return
        }
        handed(seen?.isCurrent == true ? "已交给 Mac，进度在「我的 → Mac」" : "已在这台设备上排队，进度在「我的 → Mac」")
        Task { await mac.run() }
        dismiss()
    }
}

/// The batches on the page of the Mac.
struct BatchQueueSection: View {
    let mac: MacSync
    @State private var again: (id: String, conditions: BatchTask.Conditions)?
    @State private var isAsking = false
    @State private var problem: String?

    var body: some View {
        if !mac.batches.outbox.entries.isEmpty {
            Section("交给 Mac 的批量任务") {
                if let note = mac.batches.problem ?? problem { Text(simplified: note).foregroundStyle(Color.tone(.warm)) }
                ForEach(mac.batches.outbox.entries.reversed()) { entry in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(simplified: "\(entry.submit.items.count) 项 · \(entry.submit.action == .process ? "收录并整理" : "收录")")
                        Text(simplified: state(entry)).font(.footnote).foregroundStyle(Color.tone(.muted))
                        if let note = entry.note { Text(simplified: note).font(.footnote).foregroundStyle(Color.tone(.warm)) }
                        HStack {
                            if entry.state == .held { Button("核对并重新交") { review(entry.id) } }
                            Spacer()
                            Button(entry.state == .sent ? "不再显示" : "移除", role: .destructive) { try? mac.removeBatch(entry.id) }
                        }
                        .buttonStyle(.borderless)
                    }
                    .padding(.vertical, 2)
                }
            }
            .listRowBackground(Color.tone(.soft))
            .confirmationDialog("重新交给 Mac？", isPresented: $isAsking, titleVisibility: .visible) {
                if let again {
                    Button("交给 Mac") {
                        try? mac.confirmBatch(again.id, seeing: again.conditions)
                        Task { await mac.run() }
                    }
                }
            } message: {
                if let conditions = again?.conditions {
                    Text(simplified: "节目整理模型：\(conditions.episodeModel)\n文章整理模型：\(conditions.articleModel)")
                }
            }
        }
    }

    private func state(_ entry: BatchOutbox.Entry) -> String {
        switch entry.state {
        case .queued: "等待连上 Mac 后交出"
        case .sent: "Mac 在做：完成 \(entry.done)，未完成 \(entry.failed)，共 \(entry.submit.items.count)"
        case .held: "暂停，等你确认"
        case .done: "已结束：完成 \(entry.done)，未完成 \(entry.failed)"
        }
    }

    private func review(_ id: String) {
        Task {
            guard let seen = await mac.batchConditions(), seen.isCurrent else { problem = "现在连不上 Mac，稍后再试。"; return }
            (problem, again, isAsking) = (nil, (id, seen.conditions), true)
        }
    }
}
