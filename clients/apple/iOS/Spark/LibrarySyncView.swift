import SparkCore
import SparkMobile
import SwiftUI

/// Asked once for each account, before anything goes from the library of this phone to a service or back.
struct LibrarySyncQuestion: View {
    @Environment(MobileSession.self) private var session

    var body: some View {
        if let sync = session.librarySync, sync.asks, let service = session.connection?.service.title {
            VStack(alignment: .leading, spacing: 4) {
                Text("让这台设备和 \(service) 保持一致？").fontWeight(.semibold)
                Text("你收录、改过、整理过的，以及加了星标、稍后再读或笔记的资料，会存到 \(service)，只有你自己能看到。\(service) 上你自己的文章也会存到这台设备，先取最近的 \(LibrarySync.limit) 篇，含图片和附件，建议连着无线网络开始。以后联网时自动同步，断开服务后这些资料仍留在本机资料库。")
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 24) {
                    Button("开始同步") { sync.turn(true) }.fontWeight(.medium)
                    Button("暂不同步") { sync.turn(false) }
                }
                .buttonStyle(RoomyButton())
            }
            .font(.callout).foregroundStyle(Color.tone(.ink))
            .frame(maxWidth: .infinity, alignment: .leading).padding(12)
            .background(Color.tone(.soft), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .plainRow()
        }
    }
}

/// The switch, what is going on, and the articles that wait for a decision.
struct LibrarySyncSection: View {
    let sync: LibrarySync
    let service: String
    @State private var sharing: String?

    var body: some View {
        Section {
            if let problem = sync.problem { Text(simplified: problem).foregroundStyle(Color.tone(.warm)).padding(.vertical, 4) }
            Toggle("本机资料库与 \(service) 同步", isOn: Binding(get: { sync.isOn }, set: sync.turn)).toggleStyle(.palette)
            if sync.isOn {
                if sync.isWorking {
                    LabeledContent("正在同步", value: sync.progress.map { "\($0.done) / \($0.all) 篇" } ?? "")
                } else {
                    if let last = sync.last { LabeledContent("上次同步", value: last.formatted(date: .abbreviated, time: .shortened)) }
                    Button("立即同步") { Task { await sync.run(whole: true) } }
                }
                ForEach(sync.held) { held in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: held.title).lineLimit(2)
                        switch held.reason {
                        case .shared:
                            Text("这篇在 \(service) 上共享给了别人。同步你在这里的改动会停止共享。").font(.footnote).foregroundStyle(Color.tone(.muted))
                            Button("停止共享并同步") { sharing = held.id }.font(.footnote).buttonStyle(RoomyButton())
                                .confirmationDialog("停止共享「\(held.title)」？", isPresented: Binding(get: { sharing == held.id }, set: { if !$0 { sharing = nil } }), titleVisibility: .visible) {
                                    Button("停止共享并同步", role: .destructive) { Task { await sync.allow(held) } }
                                } message: {
                                    Text("其他人将看不到这篇。需要时可以在 Mac 或网页版重新共享。")
                                }
                        case .sharedAndDeleted:
                            Text("你在这里删除了这篇，但它在 \(service) 上还共享给别人。").font(.footnote).foregroundStyle(Color.tone(.muted))
                            Button("在 \(service) 上也删除") { sharing = held.id }.font(.footnote).buttonStyle(RoomyButton())
                                .confirmationDialog("在 \(service) 上也删除「\(held.title)」？", isPresented: Binding(get: { sharing == held.id }, set: { if !$0 { sharing = nil } }), titleVisibility: .visible) {
                                    Button("停止共享并移到废纸篓", role: .destructive) { Task { await sync.allow(held) } }
                                } message: {
                                    Text("它会移到 \(service) 的废纸篓，其他人也看不到了。")
                                }
                        case .refused(let reason): Text(simplified: reason).font(.footnote).foregroundStyle(Color.tone(.muted))
                        case .notes: Text("两边都改过同一条笔记，合起来超过了长度上限。请先删短其中一条。").font(.footnote).foregroundStyle(Color.tone(.muted))
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        } footer: {
            FormWords("你收录的、改过的、整理过的，以及加了星标、稍后再读或笔记的资料会同步。订阅带来而没有动过的只留在这台设备上。报告和别人共享给你的不会存到这里。两边都改过同一篇时，两份都保留。模型密钥不会同步。")
        }
        .listRowBackground(Color.tone(.soft))
    }
}
