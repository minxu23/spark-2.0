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
    @State private var toService = false
    @State private var offer: (terms: ServiceOutbox.Terms?, remaining: Int?, isCurrent: Bool, problem: String?)?

    private var mac: MacSync? { session.mac.flatMap { $0.isPaired ? $0 : nil } }
    private var service: Connection? { session.connection.flatMap { $0.canSubmitEpisodes ? $0 : nil } }
    private var processes: Bool { request.action == .process }
    /// A service takes YouTube videos only.
    private var videos: [BatchTask.Item] { request.items.filter { $0.video != nil } }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(simplified: "已选 \(request.items.count + request.unable) 项。一次超过 \(BatchLimit.own(batchDevice)) 项，这台设备不自己做。")
                    if request.unable > 0 { Text(simplified: "其中 \(request.unable) 项没有可以交出的网址，不包括在内。") }
                }
                if mac != nil, let service {
                    Picker("交给", selection: $toService) {
                        Text("Mac").tag(false)
                        Text(simplified: service.service.title).tag(true)
                    }
                    .pickerStyle(.segmented)
                }
                if let service, toService || mac == nil {
                    serviceSections(service)
                } else if let mac {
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
                    Section { Text("还没有可以交的地方。请先到「我的」配对 Mac，或连接 Team、Cloud，再回来选。") }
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
        .task {
            if let service, let first = videos.first?.video { offer = await session.serviceBatches.conditions(service, video: first) }
        }
    }

    @ViewBuilder private func serviceSections(_ connection: Connection) -> some View {
        let left = request.items.count - videos.count
        Section("处理位置") {
            Text(simplified: connection.service.title)
            if left > 0 { Text(simplified: "这台服务只接收 YouTube 视频。\(left) 项文章或纯声音节目不会交出。") }
            if videos.isEmpty {
                EmptyView()
            } else if let offer {
                if let terms = offer.terms {
                    if processes, !terms.summarizes {
                        Text(noModel).foregroundStyle(Color.tone(.warm))
                    } else if terms.paid, let model = terms.model {
                        if processes { LabeledContent("整理模型", value: model) }
                        Text(simplified: processes ? "翻译和小结用上面的模型，费用由模型服务商向你收取。" : "只收录文字稿，不调用你付费的模型。")
                            .foregroundStyle(Color.tone(.muted))
                    } else {
                        Text("由这台服务按它自己的设置处理和整理，不另外产生模型费用。").foregroundStyle(Color.tone(.muted))
                    }
                }
                if let remaining = offer.remaining, remaining < videos.count {
                    Text(simplified: "现在还能提交 \(remaining) 次，其余在这台设备上排队。").foregroundStyle(Color.tone(.warm))
                }
                if let problem = offer.problem { Text(simplified: problem).foregroundStyle(Color.tone(.warm)) }
                else if !offer.isCurrent {
                    Text(simplified: offer.terms == nil ? "现在连不上服务，也还没看过处理条件。先存下，连上后请再确认一次。" : "现在连不上服务，以上是上次看到的。连上后条件一致才会自动交出。")
                        .foregroundStyle(Color.tone(.muted))
                }
            } else {
                ProgressView()
            }
        }
        Section {
            Button(processes ? "交给服务收录并整理" : "交给服务收录") { hand(connection) }
                .disabled(videos.isEmpty || offer == nil || offer?.isCurrent == true && offer?.terms == nil || processes && offer?.terms?.summarizes == false)
        } footer: { FormWords("只取字幕，不下载音频转写。进度和结果在「任务中心」里看。") }
    }

    private func hand(_ connection: Connection) {
        let queue = session.serviceBatches
        do {
            let added = try queue.add(videos, request.action, over: connection, agreed: offer?.terms)
            let skipped = videos.count - added
            let note = skipped > 0 ? "\(skipped) 项之前交过，没有重复交；缺小结的可以在任务中心补写。" : ""
            handed(added == 0 ? note : "\(added) 项已排队交给\(connection.service.title)，进度在「任务中心」。" + note)
        } catch {
            problem = "没有存下，请检查储存空间后重试。"
            return
        }
        Task { await queue.run(connection) }
        dismiss()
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
                            if entry.state == .held, entry.stopping != true { Button("核对并重新交") { review(entry.id) } }
                            if entry.state == .done, entry.failed > 0, entry.retrying != true {
                                Button("重试没完成的") {
                                    try? mac.retryBatch(entry.id)
                                    Task { await mac.run() }
                                }
                            }
                            Spacer()
                            Button(entry.stopping == true || entry.state == .done ? "移除" : entry.state == .sent ? "停止" : "取消这批", role: .destructive) {
                                try? mac.removeBatch(entry.id)
                                Task { await mac.run() }
                            }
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
        if entry.stopping == true { return "正在停止，连上 Mac 后生效" }
        if entry.retrying == true { return "等待连上 Mac 后重试" }
        return switch entry.state {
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

private let noModel = "这台服务上还没有选整理模型，只能取文字稿。请先在网页版的模型设置里选好，再回来交。"

/// What of the batches for this service has not reached it, on the page of its tasks.
struct ServiceBatchSection: View {
    let connection: Connection
    @Environment(MobileSession.self) private var session
    @State private var asking: ServiceOutbox.Terms?
    @State private var isAsking = false
    @State private var problem: String?

    var body: some View {
        let queue = session.serviceBatches
        let items = queue.outbox.items(of: ServiceBatches.owner(of: connection))
        let waiting = items.filter { $0.state == .queued || $0.state == .asked }
        let held = items.filter { $0.state == .held }, failed = items.filter { $0.state == .failed }
        let elsewhere = queue.outbox.items.filter { $0.state != .sent }.count - waiting.count - held.count - failed.count
        if !waiting.isEmpty || !held.isEmpty || !failed.isEmpty || elsewhere > 0 {
            VStack(alignment: .leading, spacing: 8) {
                if !waiting.isEmpty {
                    Text(simplified: "\(waiting.count) 项在这台设备上等待交出")
                    if waiting.contains(where: { $0.state == .asked }) {
                        Text("其中有的发出后没收到答复，服务可能已经收下。移除后不再核对。").foregroundStyle(Color.tone(.muted))
                    }
                    HStack(spacing: 24) {
                        Button("现在交出") { Task { await queue.run(connection) } }
                        Button("移除排队的", role: .destructive) { try? queue.remove(connection, [.queued, .asked]) }
                    }
                }
                ForEach(waiting.filter { $0.note != nil }.prefix(5)) { item in
                    HStack(alignment: .firstTextBaseline) {
                        Text(simplified: "\(item.title)：\(item.note ?? "")")
                        Spacer()
                        Button("移除", role: .destructive) { try? queue.remove(item: item.id) }
                    }
                }
                if !held.isEmpty {
                    Text(simplified: "\(held.count) 项暂停。\(held.first?.note ?? "")")
                    HStack(spacing: 24) {
                        Button("核对并重新交") { review(held[0].video) }
                        Button("移除", role: .destructive) { try? queue.remove(connection, [.held]) }
                    }
                }
                if !failed.isEmpty {
                    Text(simplified: "\(failed.count) 项没有交成：\(failed.prefix(3).map(\.title).joined(separator: "、"))。\(failed.last?.note ?? "")")
                    Button("知道了") { try? queue.remove(connection, [.failed]) }
                }
                if elsewhere > 0 { Text(simplified: "另有 \(elsewhere) 项是交给别的服务或账号的，重新连上那一个后继续。") }
                if queue.isSending { ProgressView() }
                if let note = queue.problem ?? problem { Text(simplified: note).foregroundStyle(Color.tone(.warm)) }
            }
            .buttonStyle(.borderless)
            .font(.callout)
            .disabled(queue.isSending)
            .confirmationDialog("重新交出？", isPresented: $isAsking, titleVisibility: .visible) {
                if let asking, asking.summarizes || held.contains(where: { $0.action == .collect }) {
                    Button("交给\(connection.service.title)") {
                        try? queue.confirm(connection, agreed: asking)
                        Task { await queue.run(connection) }
                    }
                }
            } message: {
                if asking?.summarizes == false {
                    Text(noModel)
                } else if let model = asking?.model {
                    Text(simplified: "整理模型：\(model)，整理的费用由模型服务商向你收取。")
                } else {
                    Text("由这台服务按它自己的设置处理，不另外产生模型费用。")
                }
            }
        }
    }

    private func review(_ video: String) {
        Task {
            let now = await session.serviceBatches.conditions(connection, video: video)
            guard now.isCurrent, let terms = now.terms else { problem = now.problem ?? "现在连不上服务，稍后再试。"; return }
            (problem, asking, isAsking) = (nil, terms, true)
        }
    }
}
