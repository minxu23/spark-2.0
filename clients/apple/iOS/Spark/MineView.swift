import SparkCore
import SparkMobile
import SwiftUI

struct MineView: View {
    let connection: Connection
    @Environment(MobileSession.self) private var session
    @Environment(Inbox.self) private var inbox
    @State private var adding = false
    @State private var size: (count: Int, bytes: Int)?
    @State private var editor: DocumentEditor?
    @Environment(Place.self) private var place
    @Environment(\.isPhone) private var isPhone

    /// On a wide window the notes, the settings and what is about the app stand in a column of their own, as on the other pages.
    private var isSplit: Bool { !isPhone && place.showsColumn }

    var body: some View {
        NavigationStack {
            Form {
                if let notice = session.notice {
                    Section {
                        Text(simplified: notice)
                        Button("知道了", action: session.clearNotice)
                    }.listRowBackground(Color.tone(.soft))
                }
                if let service, service.expiresSoon() {
                    Section {
                        Text("这台设备的授权将在 \(service.expiryDate)到期。请在到期前重新配对。").foregroundStyle(Color.tone(.warm))
                        Button("重新配对") { adding = true }
                    }
                    .listRowBackground(Color.tone(.soft))
                }
                Group { if connection.isLocal { library } else { alone } }.listRowInsets(MinePage.row)
            }
            .labeledContentStyle(QuietContent()).fontWeight(.medium)
            .formPage(appearance.palette)
            // The same width and margins as the three other pages.
            .modifier(PageMargins())
            .environment(\.defaultMinListRowHeight, 50)
            .frame(maxWidth: BlueTopMeasure.widest).frame(maxWidth: .infinity).background(Color.tone(.paper).ignoresSafeArea())
            .besideColumn(!isPhone, topped: false) {
                Form { Group { if connection.isLocal { kept } else { keptAlone } }.listRowInsets(MinePage.row) }
                    .labeledContentStyle(QuietContent()).fontWeight(.medium)
                    .formPage(appearance.palette)
                    // A form leaves room above its first title; the columns of the other pages start at the upper edge.
                    .contentMargins(.top, UIDevice.current.userInterfaceIdiom == .pad ? 0 : -10, for: .scrollContent)
                    // Not the margins of the content, which would reach under the bar at the side of a Duo.
                    .padding(.horizontal, isPhone ? 0 : BlueTopMeasure.margin).background(Color.tone(.paper, of: appearance.palette).ignoresSafeArea())
            }
            .columnButton()
            .mainPage("我的", hasColumn: !isPhone) { ToolbarItemGroup { } }
            .task(id: connection.facets.value?.total) { if connection.isLocal { size = await session.librarySize() } }
        }
        .sheet(isPresented: $adding) { AddServiceView().environment(session) }
        .sheet(item: $editor) { EditorView(editor: $0) }
    }

    /// The service that was connected, whether or not its library is the one shown.
    private var service: Connection? { connection.isLocal ? session.connection : connection }

    /// The library of this phone, with what a connected service adds to it.
    @ViewBuilder private var library: some View {
        Section {
            if let subscriptions = session.subscriptions {
                NavigationLink { SubscriptionsView(subscriptions: subscriptions).subPage() } label: {
                    LabeledContent("订阅", value: subscriptions.feeds.isEmpty ? "无" : "\(subscriptions.feeds.count) 个")
                }
            }
            if let episodes = session.episodes {
                NavigationLink { JobsView(episodes: episodes).subPage() } label: {
                    LabeledContent("整理任务", value: episodes.open.isEmpty ? "无" : "\(episodes.open.count) 个")
                }
            }
            waiting
            if let service, service.hasTasks { tasks(service) }
        } header: {
            VStack(alignment: .leading, spacing: 20) {
                Text(simplified: state).font(.meta).foregroundStyle(Color.tone(.muted)).padding(.leading, -MinePage.row.leading)
                FormWords("内容").lettered(.formHead).fontWeight(.semibold).padding(.leading, -MinePage.row.leading)
            }
        }
        .listRowBackground(Color.tone(.soft))
        drafts
        if let sync = session.librarySync, sync.isPossible, let title = service?.service.title { LibrarySyncSection(sync: sync, service: title) }
        if let mac = session.mac { MacSection(mac: mac) { adding = true } }
        if !isSplit { NotesSection(connection: connection) }
        Section {
            if let service {
                NavigationLink { ServicePage().subPage() } label: {
                    LabeledContent(service.service.title, value: "已连接")
                }
            } else {
                // The welcome page says the same, but nobody who is in the library comes there.
                if session.restoring {
                    HStack(spacing: 10) { ProgressView(); Text("正在连接上次的服务…") }.foregroundStyle(Color.tone(.muted))
                } else if let problem = session.restoreProblem {
                    Text(simplified: problem).foregroundStyle(Color.tone(.warm))
                    Button("重新连接", action: session.restore)
                    GiveUpButton()
                } else if session.isExpired {
                    Text("上次的服务授权已到期。重新配对后可以接着用，也可以放弃它，只用本机资料库。").foregroundStyle(Color.tone(.muted))
                    GiveUpButton()
                }
                Button("连接 Team 或 Cloud") { adding = true }
            }
        } header: {
            FormWords("服务").lettered(.formHead).fontWeight(.semibold).padding(.leading, -MinePage.row.leading)
        }
        .listRowBackground(Color.tone(.soft))
        if !isSplit { kept(withNotes: false) }
    }

    /// What goes to the column: the notes, the settings and what is about the app.
    private var kept: some View { kept(withNotes: true) }

    @ViewBuilder private func kept(withNotes: Bool) -> some View {
        if withNotes { NotesSection(connection: connection) }
        Section {
            NavigationLink("阅读与外观") { StyleView(sample: true).subPage() }
            if let episodes = session.episodes {
                NavigationLink { AssistantView(assistant: episodes.assistant).subPage() } label: {
                    LabeledContent("助手与模型", value: episodes.assistant.choice?.model ?? "未选择")
                }
            }
        } header: {
            FormWords("设置").lettered(.formHead).fontWeight(.semibold).padding(.leading, -MinePage.row.leading)
        }
        .listRowBackground(Color.tone(.soft))
        about
    }

    /// How much is here, and whether it is kept with a service.
    private var state: String {
        var words = ["本机资料库"]
        if let size { words += ["\(size.count) 篇", Int64(size.bytes).formatted(.byteCount(style: .file))] }
        if let service {
            words.append(session.isOffline ? "离线" : session.librarySync?.isOn == true ? "已与 \(service.service.title) 同步" : "未与 \(service.service.title) 同步")
        }
        return words.joined(separator: "，")
    }

    /// A service without the library of this phone.
    @ViewBuilder private var alone: some View {
        ServiceFacts(connection: connection)
        Section { waiting }.listRowBackground(Color.tone(.soft))
        drafts
        if connection.hasTasks { Section { tasks(connection) }.listRowBackground(Color.tone(.soft)) }
        if !isSplit { keptAlone }
        if session.hasLibrary {
            Section { Button("回到本机资料库", action: session.showLibrary) }.listRowBackground(Color.tone(.soft))
        }
        if !isSplit { about }
    }

    @ViewBuilder private var keptAlone: some View {
        Section { NavigationLink("阅读与外观") { StyleView(sample: true).subPage() } }.listRowBackground(Color.tone(.soft))
        NotesSection(connection: connection)
        ServiceSettings(connection: connection)
        if isSplit { about }
    }

    private var waiting: some View {
        NavigationLink { InboxView(connection: service ?? connection).subPage() } label: {
            LabeledContent("待提交", value: inbox.waiting == 0 ? "无" : "\(inbox.waiting) 条")
        }
    }

    private func tasks(_ service: Connection) -> some View {
        NavigationLink("任务中心") { TasksView(connection: service).subPage() }
    }

    @ViewBuilder private var drafts: some View {
        let owners = [connection, service].compactMap { $0 }.reduce(into: [Connection]()) { all, one in if !all.contains(where: { $0 === one }) { all.append(one) } }
        if owners.contains(where: { !$0.drafts.drafts.isEmpty }) {
            Section {
                ForEach(owners, id: \.id) { owner in
                    ForEach(owner.drafts.drafts) { draft in Button(draft.title) { editor = owner.editor(draft.id) } }
                }
            } header: {
                FormWords("没保存的修改").lettered(.formHead).fontWeight(.semibold).padding(.leading, -MinePage.row.leading)
            }
            .listRowBackground(Color.tone(.soft))
        }
    }

    private var about: some View {
        Section {
            if let expiry = Installation.expiry {
                LabeledContent("版本有效期至", value: expiry.formatted(date: .long, time: .shortened))
            }
            LabeledContent("版本", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
            NavigationLink("开源许可") { LicensesView().subPage() }
        } header: {
            FormWords("关于").lettered(.formHead).fontWeight(.semibold).padding(.leading, -MinePage.row.leading)
        } footer: {
            FormWords((Installation.expiry == nil ? "" : "到期前接上 Mac 重新安装，直接覆盖，不要先删除 App。")
                      + (connection.isLocal ? session.librarySync?.isOn == true ? "资料库存在这台设备上，也会随设备备份。没有同步到服务的资料，删除 App 会一起删掉。"
                         : "资料库存在这台设备上，会随设备备份。删除 App 会一起删掉。以前同步到服务的，仍在服务上。" : ""))
        }
        .listRowBackground(Color.tone(.soft))
    }
}

private struct PageMargins: ViewModifier {
    func body(content: Content) -> some View {
        content.contentMargins(.horizontal, BlueTopMeasure.margin, for: .scrollContent)
    }
}

/// The measures of the prototype for the cards of 「我的」.
private enum MinePage {
    static let row = EdgeInsets(top: 4, leading: 14, bottom: 4, trailing: 14)
}

/// The highlights, notes and places of one connection on this device.
private struct NotesSection: View {
    let connection: Connection
    @Environment(MobileSession.self) private var session
    @State private var erasing = false
    /// Made on request, because it asks the service for the titles.
    @State private var export: String?

    var body: some View {
        Section {
            if let problem = connection.store.problem ?? connection.sync.problem { Text(simplified: problem).foregroundStyle(Color.tone(.warm)) }
            if connection.sync.isPossible {
                Toggle("在我的设备之间同步", isOn: Binding(get: { connection.sync.isOn }, set: connection.sync.turn)).toggleStyle(.palette)
                if connection.sync.isOn, connection.sync.waiting > 0 {
                    LabeledContent("还没有同步", value: "\(connection.sync.waiting) 篇")
                }
            }
            LabeledContent("有笔记的文章", value: "\(connection.store.noted) 篇")
            if let export {
                ShareLink("导出笔记", item: export, preview: SharePreview("Spark 笔记"))
            } else {
                Button("导出笔记") { Task { export = await connection.exportNotes() } }.disabled(connection.store.noted == 0)
            }
            Button("删除这台设备上的笔记和进度", role: .destructive) { erasing = true }
                .disabled(connection.store.isEmpty && connection.store.problem == nil)
                .confirmationDialog("删除这台设备上的笔记和进度？", isPresented: $erasing, titleVisibility: .visible) {
                    Button(connection.store.problem == nil ? "删除 \(connection.store.noted) 篇的笔记和全部进度" : "删除全部笔记和进度", role: .destructive) { connection.store.erase(); export = nil }
                } message: {
                    Text(simplified: connection.store.problem == nil ? connection.sync.isOn || connection.isLocal && session.librarySync?.isOn == true && session.connection?.sync.isOn == true
                         ? "只删除这台设备上的。已经同步的仍在服务上，打开文章时会再次显示。还没有同步的不能恢复。" : "删除后不能恢复。需要的话，先导出笔记。服务上的资料不受影响。"
                         : "读不出来的笔记也会删掉，不能恢复。服务上的资料不受影响。")
                }
        } header: {
            FormWords("笔记与进度").lettered(.formHead).fontWeight(.semibold).padding(.leading, -MinePage.row.leading)
        } footer: {
            FormWords(connection.isLocal ? session.librarySync?.isOn == true && session.connection?.sync.isOn == true
                ? "已同步的资料，划线、笔记、读后感、星标、稍后再读、已读和读到的位置也会同步，只有你自己能看到。" : "划线、笔记、星标、已读和读到的位置存在这台设备上，现在不同步。以前同步过的仍在服务上。" : connection.sync.isOn
                ? "划线、笔记、读后感、星标、已读和读到的位置会存到 \(connection.service.title)，只有你自己能看到。没有网络时先存在这台设备上，连上后再同步。"
                : "新的划线、笔记、星标、已读和读到的位置只存在这台设备上，以前同步过的仍在服务上。断开连接后仍会保留，重新连接同一个账号就能看到。")
        }
        .listRowBackground(Color.tone(.soft))
        .onChange(of: connection.store.stamp) { export = nil }
    }
}

/// Where the service is and who this device is there.
private struct ServiceFacts: View {
    let connection: Connection

    var body: some View {
        Section {
            LabeledContent("服务", value: connection.service.title)
            LabeledContent("地址", value: connection.route.addresses.first?.host() ?? "")
            LabeledContent("工作空间", value: String(connection.info.workspace.prefix(8)))
            LabeledContent("身份", value: connection.info.parsedRole?.title ?? connection.info.role)
            LabeledContent("授权到期", value: connection.expiryDate)
        } header: {
            FormWords("已连接的服务").lettered(.formHead).fontWeight(.semibold).padding(.leading, -MinePage.row.leading)
        }
        .listRowBackground(Color.tone(.soft))
    }
}

/// What this device keeps of the service, and the way out.
private struct ServiceSettings: View {
    let connection: Connection
    @Environment(MobileSession.self) private var session
    @State private var adding = false
    @State private var leaving = false

    var body: some View {
        if connection.offline.isPossible, connection.canWrite {
            Section {
                if let problem = connection.offline.problem { Text(simplified: problem).foregroundStyle(Color.tone(.warm)) }
                Toggle("离线保存我自己的文章", isOn: Binding(get: { connection.offline.isOn }, set: connection.offline.turn)).toggleStyle(.palette)
                    .disabled(!session.remembers)
                if connection.offline.isOn {
                    LabeledContent("已保存", value: "\(connection.offline.entries.count) 篇，" + Int64(connection.offline.bytes).formatted(.byteCount(style: .file)))
                }
            } footer: {
                FormWords("打开后，你在这里读过的自己的文章会加密存在这台设备上，没有网络时也能读，不含图片、附件、节目和报告。别人共享给你的不会保存。关闭、断开连接，或联网后得知授权被解除时，会全部删掉。需要先打开下面的「保持连接」。")
            }
            .listRowBackground(Color.tone(.soft))
        }
        Section {
            Toggle("在这台设备上保持连接", isOn: Binding(get: { session.remembers }, set: session.setRemember))
                .toggleStyle(.palette)
        } footer: {
            FormWords("打开后，凭据存入这台设备的钥匙串，不会同步到 iCloud。" + (session.librarySync?.isOn == true ? "资料库同步打开着，你自己的文章也存在这台设备的本机资料库里，断开后仍会留下。"
                : "除了你打开离线保存的文章，手机上只存你自己文章里划线的那几句，和没保存完的修改。") + "关闭时，离线保存的文章会一起删掉。")
        }
        .listRowBackground(Color.tone(.soft))
        Section {
            Button("连接其他服务") { adding = true }
                .sheet(isPresented: $adding) { AddServiceView().environment(session) }
            Button("断开连接", role: .destructive) { leaving = true }
                .confirmationDialog("断开 \(connection.service.title)？", isPresented: $leaving, titleVisibility: .visible) {
                    Button("断开连接", role: .destructive) { Task { await session.disconnect() } }
                } message: {
                    Text(simplified: "服务会解除这台设备的授权。再次使用时需要重新配对，服务上的资料不受影响。"
                         + (connection.drafts.drafts.isEmpty ? "" : "这台设备上有 \(connection.drafts.drafts.count) 篇没保存的修改，会一起删掉。"))
                }
        } footer: {
            FormWords("只有你确认的提交、保存、移到废纸篓、任务操作、你自己的阅读记录和你打开的资料库同步，会改动服务上的资料。")
        }
        .listRowBackground(Color.tone(.soft))
    }
}

/// The connected service, on a page of its own beside the library of this phone.
private struct ServicePage: View {
    @Environment(MobileSession.self) private var session
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            if let service = session.connection {
                ServiceFacts(connection: service)
                NotesSection(connection: service)
                ServiceSettings(connection: service)
            }
        }
        .labeledContentStyle(QuietContent()).fontWeight(.medium)
        .formPage(appearance.palette)
        .centred()
        .smallTitle(session.connection?.service.title ?? "服务")
        .onChange(of: session.connection == nil) { if session.connection == nil { dismiss() } }
    }
}

private extension Connection {
    var expiryDate: String { Date(timeIntervalSince1970: Double(expires)).formatted(date: .long, time: .omitted) }
}

private extension ServiceRole {
    var title: String {
        switch self {
        case .owner: "所有者"
        case .member: "成员"
        case .guest: "访客"
        }
    }
}

/// The formulas are drawn by KaTeX, whose license asks to be shown.
private struct LicensesView: View {
    @State private var text = ""

    var body: some View {
        ScrollView { Text(verbatim: text).font(.footnote).foregroundStyle(Color.tone(.ink)).frame(maxWidth: .infinity, alignment: .leading).padding(21) }
            .background(Color.tone(.paper))
            .smallTitle("开源许可")
            .task {
                let all = Bundle.main.url(forResource: "LICENSES", withExtension: "txt").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
                text = all.range(of: "\nKaTeX").map { String(all[$0.lowerBound...].dropFirst()) } ?? all
                let fonts = Bundle.main.url(forResource: "OFL", withExtension: "txt").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
                if !fonts.isEmpty { text += "\n\n" + fonts }
            }
    }
}
