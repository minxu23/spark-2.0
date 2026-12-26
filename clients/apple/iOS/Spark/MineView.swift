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
            CardForm {
                if let notice = session.notice {
                    Section {
                        Text(simplified: notice)
                        Button("知道了", action: session.clearNotice)
                    }.listRowBackground(Color.tone(.soft))
                }
                if let service, service.expiresSoon() {
                    Section {
                        Text("这台设备的授权将在\(service.expiryDate)到期。请在到期前重新配对。").foregroundStyle(Color.tone(.warm))
                        Button("重新配对") { adding = true }
                    }
                    .listRowBackground(Color.tone(.soft))
                }
                if connection.isLocal { library } else { alone }
            }
            .labeledContentStyle(QuietContent()).fontWeight(.medium)
            .formPage(appearance.palette)
            // The same width and margins as the three other pages.
            .modifier(PageMargins())
            .frame(maxWidth: BlueTopMeasure.widest).frame(maxWidth: .infinity).background(Color.tone(.paper).ignoresSafeArea())
            .besideColumn(!isPhone, topped: false) {
                CardForm { if connection.isLocal { kept } else { keptAlone } }
                    .labeledContentStyle(QuietContent()).fontWeight(.medium)
                    .formPage(appearance.palette)
                    // The same margins as the main column, so the cards of the two line up.
                    .modifier(PageMargins()).background(Color.tone(.paper, of: appearance.palette).ignoresSafeArea())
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
                CardLink { SubscriptionsView(subscriptions: subscriptions).subPage() } label: {
                    LabeledContent("订阅", value: subscriptions.feeds.isEmpty ? "无" : "\(subscriptions.feeds.count)个")
                }
            }
            if let episodes = session.episodes {
                CardLink { JobsView(episodes: episodes).subPage() } label: {
                    LabeledContent("整理任务", value: episodes.open.isEmpty ? "无" : "\(episodes.open.count)个")
                }
            }
            waiting
            if let service, service.hasTasks { tasks(service) }
        } header: {
            VStack(alignment: .leading, spacing: 22) {
                Text(simplified: state).font(.meta).foregroundStyle(Color.tone(.muted)).modifier(HeadLine())
                CardHead("内容")
            }
        }
        .listRowBackground(Color.tone(.soft))
        drafts
        if let sync = session.librarySync, sync.isPossible, let title = service?.service.title { LibrarySyncSection(sync: sync, service: title) }
        if let mac = session.mac { MacSection(mac: mac) { adding = true } }
        if !isSplit { NotesSection(connection: connection) }
        Section {
            if let service {
                CardLink { ServicePage().subPage() } label: {
                    LabeledContent(service.service.title, value: "已连接")
                }
            } else {
                // The welcome page says the same, but nobody who is in the library comes there.
                if session.restoring {
                    HStack(spacing: 10) { ProgressView(); Text("正在连接上次的服务…") }.foregroundStyle(Color.tone(.muted))
                } else if let problem = session.restoreProblem {
                    Text(simplified: problem).foregroundStyle(Color.tone(.warm)).padding(.vertical, 4)
                    Button("重新连接", action: session.restore)
                    GiveUpButton()
                } else if session.isExpired {
                    Text("上次的服务授权已到期。重新配对后可以接着用，也可以放弃它，只用本机资料库。").foregroundStyle(Color.tone(.muted))
                    GiveUpButton()
                }
                Button("连接 Team 或 Cloud") { adding = true }
            }
        } header: {
            CardHead("服务")
        }
        .listRowBackground(Color.tone(.soft))
        if !isSplit { kept(withNotes: false) }
    }

    /// What goes to the column: the notes, the settings and what is about the app.
    private var kept: some View { kept(withNotes: true) }

    @ViewBuilder private func kept(withNotes: Bool) -> some View {
        if withNotes { NotesSection(connection: connection) }
        Section {
            CardLink("阅读与外观") { StyleView(sample: true).subPage() }
            CardLink("联网与花费") { SpendingPage().subPage() }
            if let episodes = session.episodes {
                CardLink { AssistantView(assistant: episodes.assistant).subPage() } label: {
                    // The name stays on one line and gives way, never the row's own words.
                    HStack(spacing: 8) {
                        Text("助手与模型").fixedSize()
                        Spacer(minLength: 0)
                        Text(episodes.assistant.choice.map { ModelChoice.short($0.model) } ?? "未选择")
                            .lineLimit(1).truncationMode(.middle).lettered(.status).foregroundStyle(Color.tone(.muted))
                    }
                }
            }
        } header: {
            CardHead("设置")
        }
        .listRowBackground(Color.tone(.soft))
        about
    }

    /// How much is here, and whether it is kept with a service.
    private var state: String {
        var words = ["本机资料库"]
        if let size { words += ["\(size.count)篇", Int64(size.bytes).formatted(.byteCount(style: .file))] }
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
        Section { CardLink("阅读与外观") { StyleView(sample: true).subPage() } }.listRowBackground(Color.tone(.soft))
        NotesSection(connection: connection)
        ServiceSettings(connection: connection)
        if isSplit { about }
    }

    private var waiting: some View {
        CardLink { InboxView(connection: service ?? connection).subPage() } label: {
            LabeledContent("待提交", value: inbox.waiting == 0 ? "无" : "\(inbox.waiting)条")
        }
    }

    private func tasks(_ service: Connection) -> some View {
        CardLink("任务中心") { TasksView(connection: service).subPage() }
    }

    @ViewBuilder private var drafts: some View {
        let owners = [connection, service].compactMap { $0 }.reduce(into: [Connection]()) { all, one in if !all.contains(where: { $0 === one }) { all.append(one) } }
        if owners.contains(where: { !$0.drafts.drafts.isEmpty }) {
            Section {
                ForEach(owners, id: \.id) { owner in
                    ForEach(owner.drafts.drafts) { draft in Button(draft.title) { editor = owner.editor(draft.id) } }
                }
            } header: {
                CardHead("没保存的修改")
            }
            .listRowBackground(Color.tone(.soft))
        }
    }

    private var about: some View {
        Section {
            if let expiry = Installation.expiry {
                LabeledContent("版本有效期至", value: expiry.momentWords)
            }
            LabeledContent("版本", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
            CardLink("开源许可") { LicensesView().subPage() }
        } header: {
            CardHead("关于")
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

/// The parts of a form as the prototype draws them: cards with corners of 16, rows of 50, 22 between the parts.
/// The list of the system gives its cards corners of its own, so these are drawn here. Before iOS 18 it stays that list.
private struct CardForm<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        if #available(iOS 18, *) {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    ForEach(sections: content) { section in
                        VStack(alignment: .leading, spacing: 8) {
                            section.header
                            if !section.content.isEmpty {
                                VStack(spacing: 0) {
                                    ForEach(section.content) { row in
                                        if row.id != section.content.first?.id { Color.tone(.rule).frame(height: 1).padding(.horizontal, 14) }
                                        row.padding(.vertical, 4).frame(maxWidth: .infinity, minHeight: 50, alignment: .leading).padding(.horizontal, 14)
                                    }
                                }
                                .background(Color.tone(.soft), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            }
                            section.footer.font(.footnote).padding(.horizontal, 14)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 22)
            }
            .buttonStyle(CardButton())
            .labeledContentStyle(CardContent())
            .environment(\.isInCards, true)
        } else {
            // The rows of the list keep the room they had before the cards.
            Form { Group { content }.listRowInsets(EdgeInsets(top: 4, leading: 14, bottom: 4, trailing: 14)) }
                .environment(\.defaultMinListRowHeight, 50)
        }
    }
}

/// The whole width of its row can be tapped.
private struct CardButton: PrimitiveButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        Button(role: configuration.role, action: configuration.trigger) {
            configuration.label.padding(.vertical, 4).frame(maxWidth: .infinity, minHeight: 42, alignment: .leading).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(configuration.role == .destructive ? Color.red : .tone(enabled ? .accent : .muted))
        .opacity(enabled ? 1 : 0.6)
    }
}

private struct CardContent: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 11) {
            configuration.label.frame(maxWidth: .infinity, alignment: .leading)
            configuration.content.lettered(.status).foregroundStyle(Color.tone(.muted)).multilineTextAlignment(.trailing)
        }
    }
}

/// A row that leads to another page.
struct CardLink<Destination: View, Label: View>: View {
    @ViewBuilder var destination: () -> Destination
    @ViewBuilder var label: () -> Label
    @Environment(\.isInCards) private var isInCards

    var body: some View {
        if isInCards {
            NavigationLink(destination: destination) {
                HStack(spacing: 11) {
                    label().frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(Color.tone(.muted)).accessibilityHidden(true)
                }
                .frame(minHeight: 42).contentShape(.rect)
            }
            .buttonStyle(.plain)
        } else {
            NavigationLink(destination: destination, label: label)
        }
    }
}

extension CardLink where Label == Text {
    init(_ title: String, @ViewBuilder destination: @escaping () -> Destination) {
        self.init(destination: destination) { Text(title) }
    }
}

/// The words above a card.
struct CardHead: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View { FormWords(text).lettered(.formHead).fontWeight(.semibold).modifier(HeadLine()) }
}

/// The list of the system sets its titles further in than its cards.
private struct HeadLine: ViewModifier {
    @Environment(\.isInCards) private var isInCards

    func body(content: Content) -> some View { content.padding(.leading, isInCards ? 0 : -14) }
}

extension EnvironmentValues {
    var isInCards: Bool {
        get { self[InCards.self] }
        set { self[InCards.self] = newValue }
    }
}

private struct InCards: EnvironmentKey {
    static let defaultValue = false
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
            if let problem = connection.store.problem ?? connection.sync.problem { Text(simplified: problem).foregroundStyle(Color.tone(.warm)).padding(.vertical, 4) }
            if connection.sync.isPossible {
                Toggle("在我的设备之间同步", isOn: Binding(get: { connection.sync.isOn }, set: connection.sync.turn)).toggleStyle(.palette)
                if connection.sync.isOn, connection.sync.waiting > 0 {
                    LabeledContent("还没有同步", value: "\(connection.sync.waiting)篇")
                }
            }
            LabeledContent("有笔记的文章", value: "\(connection.store.noted)篇")
            if let export {
                // Ready to share: the icon says so. A share link takes no style from the card, so it is given the whole row here.
                ShareLink(item: export, preview: SharePreview("Spark 笔记")) {
                    Label("导出笔记", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity, minHeight: 42, alignment: .leading).contentShape(.rect)
                }
                .buttonStyle(.plain).foregroundStyle(Color.tone(.accent))
            } else {
                Button("导出笔记") { Task { export = await connection.exportNotes() } }.disabled(connection.store.noted == 0)
            }
            Button("删除这台设备上的笔记和进度", role: .destructive) { erasing = true }
                .disabled(connection.store.isEmpty && connection.store.problem == nil)
                .confirmationDialog("删除这台设备上的笔记和进度？", isPresented: $erasing, titleVisibility: .visible) {
                    Button(connection.store.problem == nil ? "删除\(connection.store.noted)篇的笔记和全部进度" : "删除全部笔记和进度", role: .destructive) { connection.store.erase(); export = nil }
                } message: {
                    Text(simplified: connection.store.problem == nil ? connection.sync.isOn || connection.isLocal && session.librarySync?.isOn == true && session.connection?.sync.isOn == true
                         ? "只删除这台设备上的。已经同步的仍在服务上，打开文章时会再次显示。还没有同步的不能恢复。" : "删除后不能恢复。需要的话，先导出笔记。服务上的资料不受影响。"
                         : "读不出来的笔记也会删掉，不能恢复。服务上的资料不受影响。")
                }
        } header: {
            CardHead("笔记与进度")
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
            CardHead("已连接的服务")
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
                if let problem = connection.offline.problem { Text(simplified: problem).foregroundStyle(Color.tone(.warm)).padding(.vertical, 4) }
                Toggle("离线保存我自己的文章", isOn: Binding(get: { connection.offline.isOn }, set: connection.offline.turn)).toggleStyle(.palette)
                    .disabled(!session.remembers)
                if connection.offline.isOn {
                    LabeledContent("已保存", value: "\(connection.offline.entries.count)篇，" + Int64(connection.offline.bytes).formatted(.byteCount(style: .file)))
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
                         + (connection.drafts.drafts.isEmpty ? "" : "这台设备上有\(connection.drafts.drafts.count)篇没保存的修改，会一起删掉。"))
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
    var expiryDate: String { Date(timeIntervalSince1970: Double(expires)).dateWords }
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
