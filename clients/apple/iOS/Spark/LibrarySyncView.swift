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
                    Button("分开存放") { sync.turn(false) }
                }
                .buttonStyle(RoomyButton())
            }
            .font(.callout).foregroundStyle(Color.tone(.ink))
            .frame(maxWidth: .infinity, alignment: .leading).padding(12)
            .background(Color.tone(.soft), in: RoundedRectangle(cornerRadius: 8))
            .plainRow()
        }
    }
}

/// Sync belongs to the active service and is available only for permitted personal libraries.
struct LibrarySyncView: View {
    @StudyLanguage private var t
    @Environment(MobileSession.self) private var session

    var body: some View {
        AccountPage(t("资料库同步", "Library sync")) {
            if let service = session.connection {
                if let sync = session.librarySync, sync.isPossible {
                    LibrarySyncSection(sync: sync, service: service.service.title, standalone: true)
                        .id(service.id)
                } else {
                    AccountNote(t("当前服务或身份无法同步本机资料库。",
                                  "The current service or role does not support syncing the on-device library."))
                }
            } else {
                AccountNote(t("连接 Team 或 Cloud 后可查看资料库同步设置。",
                              "Connect Team or Cloud to see library sync settings."))
            }
        }
    }
}

/// The same controls work in the dedicated page and in the original settings forms.
struct LibrarySyncSection: View {
    let sync: LibrarySync
    let service: String
    var standalone = false
    @StudyLanguage private var t
    @Environment(MobileSession.self) private var session
    @State private var sharing: LibrarySync.Held?

    var body: some View {
        if standalone {
            problem
            AccountGroup { controls }
            AccountNote(explanation)
            if sync.isOn, !sync.held.isEmpty {
                AccountGroup(t("需要处理", "Needs attention")) { heldRows }
            }
        } else {
            Section {
                problem
                controls
                if sync.isOn { heldRows }
            } footer: { FormWords(explanation) }
                .listRowBackground(Color.tone(.soft))
        }
    }

    @ViewBuilder private var problem: some View {
        if let problem = sync.problem {
            Text(simplified: problem).foregroundStyle(Color.tone(.warm)).font(.footnote)
                .padding(.vertical, 4)
        }
    }

    @ViewBuilder private var controls: some View {
        Toggle(t("本机资料库与 \(service) 同步", "Sync on-device library with \(service)"),
               isOn: Binding(get: { sync.isOn }, set: { on in
                   guard session.librarySync === sync, sync.isPossible else { return }
                   sync.turn(on)
               }))
            .toggleStyle(.palette).frame(minHeight: 51)
            .accessibilityIdentifier("spark.mine.sync.toggle")
        if sync.isOn {
            if sync.isWorking {
                status(t("正在同步", "Syncing"),
                       value: sync.progress.map { "\($0.done.formatted()) / \($0.all.formatted())" })
            } else {
                if let last = sync.last {
                    status(t("上次同步", "Last synced"), value: last.syncWords)
                }
                Button(t("立即同步", "Sync now")) {
                    Task {
                        guard session.librarySync === sync else { return }
                        await sync.run(whole: true)
                    }
                }
                .buttonStyle(RoomyButton()).frame(minHeight: 51)
            }
        }
    }

    @ViewBuilder private func status(_ label: String, value: String?) -> some View {
        if standalone { AccountRow(label: label, value: value) }
        else { LabeledContent(label, value: value ?? "") }
    }

    private var heldRows: some View {
        ForEach(sync.held) { held in
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: held.title).font(.subheadline.weight(.medium))
                    .foregroundStyle(Color.tone(.ink))
                switch held.reason {
                case .shared:
                    AccountNote(t("这篇在 \(service) 上共享给了别人。同步这里的改动会停止共享。",
                                  "This item is shared on \(service). Syncing your changes will stop sharing it."))
                    confirmation(
                        held,
                        button: t("停止共享并同步", "Stop sharing and sync"),
                        title: t("停止共享「\(held.title)」？", "Stop sharing “\(held.title)”?"),
                        action: t("停止共享并同步", "Stop sharing and sync"),
                        message: t("其他人将看不到这篇。可在 Mac 或网页版重新共享。",
                                   "Others will lose access. You can share it again on Mac or the web.")
                    )
                case .sharedAndDeleted:
                    AccountNote(t("你在这里删除了这篇，但它在 \(service) 上还共享给别人。",
                                  "You deleted this item here. It is still shared on \(service)."))
                    confirmation(
                        held,
                        button: t("在 \(service) 上也删除", "Also delete on \(service)"),
                        title: t("在 \(service) 上也删除「\(held.title)」？", "Also delete “\(held.title)” on \(service)?"),
                        action: t("停止共享并移到废纸篓", "Stop sharing and move to Trash"),
                        message: t("它会移到 \(service) 的废纸篓，其他人也看不到了。",
                                   "This moves it to Trash on \(service) and removes access for others.")
                    )
                case .refused(let reason):
                    AccountNote(reason)
                case .notes:
                    AccountNote(t("两边都改过同一条笔记，合起来超过了长度上限。请先删短其中一条。",
                                  "The combined edits to this note are too long. Shorten one copy before syncing."))
                }
            }
            .padding(.vertical, standalone ? 10 : 4)
        }
    }

    private func confirmation(_ held: LibrarySync.Held, button: String, title: String, action: String, message: String) -> some View {
        Button(button) { sharing = held }
            .buttonStyle(RoomyButton())
            .confirmationDialog(title, isPresented: Binding(
                get: { sharing == held },
                set: { if !$0, sharing == held { sharing = nil } }
            ), titleVisibility: .visible) {
                Button(action, role: .destructive) {
                    Task {
                        guard session.librarySync === sync, sync.isOn, sync.isPossible, sync.held.contains(held) else { return }
                        await sync.allow(held)
                    }
                }
            } message: { Text(message) }
    }

    private var explanation: String {
        t("你收录、编辑、整理过的资料，以及带星标、稍后再读或笔记的资料会同步。订阅带来但未动过的内容只留在本机。报告和别人共享给你的资料不会存到本机。两边都改过同一篇时，两份都保留。模型密钥不会同步。",
          "Materials you collect, edit, process, star, save for later or annotate are synced. Untouched subscription items stay on this device. Reports and items shared with you are excluded. Conflicting edits are kept as separate copies. Model keys never sync.")
    }
}
