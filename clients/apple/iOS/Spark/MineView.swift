import SparkCore
import SparkMobile
import SwiftUI

struct MineView: View {
    let connection: Connection
    @Environment(MobileSession.self) private var session
    @Environment(Inbox.self) private var inbox
    @State private var adding = false
    @State private var leaving = false
    @State private var erasing = false
    /// Made on request, because it asks the service for the titles.
    @State private var export: String?
    @State private var editor: DocumentEditor?

    var body: some View {
        NavigationStack {
            Form {
                if let notice = session.notice {
                    Section {
                        Text(simplified: notice)
                        Button("知道了", action: session.clearNotice)
                    }.listRowBackground(Color.tone(.soft))
                }
                if connection.expiresSoon() {
                    Section {
                        Text("这台设备的授权将在 \(expiry)到期。请在到期前重新配对。").foregroundStyle(Color.tone(.warm))
                        Button("重新配对") { adding = true }
                    }
                    .listRowBackground(Color.tone(.soft))
                }
                if connection.isLocal {
                    LibrarySection(connection: connection) { adding = true }
                } else {
                    Section {
                        LabeledContent("服务", value: connection.service.title)
                        LabeledContent("地址", value: connection.route.addresses.first?.host() ?? "")
                        LabeledContent("工作空间", value: String(connection.info.workspace.prefix(8)))
                        LabeledContent("身份", value: connection.info.parsedRole?.title ?? connection.info.role)
                        LabeledContent("授权到期", value: expiry)
                    } header: {
                        FormWords("已连接的服务")
                    }
                    .listRowBackground(Color.tone(.soft))
                }
                if let sync = session.librarySync, sync.isPossible, let service = session.connection?.service.title { LibrarySyncSection(sync: sync, service: service) }
                if connection.isLocal, let subscriptions = session.subscriptions {
                    Section {
                        NavigationLink { SubscriptionsView(subscriptions: subscriptions).solidTop().aboveTabs() } label: {
                            LabeledContent("订阅", value: subscriptions.feeds.isEmpty ? "" : "\(subscriptions.feeds.count) 个")
                        }
                        if let episodes = session.episodes {
                            NavigationLink { JobsView(episodes: episodes).solidTop().aboveTabs() } label: {
                                LabeledContent("整理任务", value: episodes.open.isEmpty ? "" : "\(episodes.open.count) 个")
                            }
                            NavigationLink { AssistantView(assistant: episodes.assistant).solidTop().aboveTabs() } label: {
                                LabeledContent("助手与模型", value: episodes.assistant.choice?.model ?? "未选择")
                            }
                        }
                    }
                    .listRowBackground(Color.tone(.soft))
                }
                Section {
                    NavigationLink { InboxView(connection: connection).solidTop().aboveTabs() } label: {
                        LabeledContent("待提交", value: inbox.waiting == 0 ? "" : "\(inbox.waiting)")
                    }
                }
                .listRowBackground(Color.tone(.soft))
                if !connection.drafts.drafts.isEmpty {
                    Section {
                        ForEach(connection.drafts.drafts) { draft in Button(draft.title) { editor = connection.editor(draft.id) } }
                    } header: {
                        FormWords("没保存的修改")
                    }
                    .listRowBackground(Color.tone(.soft))
                }
                if connection.hasTasks {
                    Section { NavigationLink { TasksView(connection: connection).solidTop().aboveTabs() } label: { Label("任务中心", image: "Tasks") } }
                        .listRowBackground(Color.tone(.soft))
                }
                Section { NavigationLink("阅读与外观") { StyleView(sample: true).solidTop().aboveTabs() } }.listRowBackground(Color.tone(.soft))
                Section {
                    if let problem = connection.store.problem ?? connection.sync.problem { Text(simplified: problem).foregroundStyle(Color.tone(.warm)) }
                    if connection.sync.isPossible {
                        Toggle("在我的设备之间同步", isOn: Binding(get: { connection.sync.isOn }, set: connection.sync.turn)).tint(Color.tone(.signal))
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
                } header: {
                    FormWords("笔记与进度")
                } footer: {
                    FormWords(connection.isLocal ? session.librarySync?.isOn == true && session.connection?.sync.isOn == true
                        ? "已同步的资料，划线、笔记、读后感、星标、稍后再读、已读和读到的位置也会同步，只有你自己能看到。" : "划线、笔记、星标、已读和读到的位置存在这台设备上，现在不同步。以前同步过的仍在服务上。" : connection.sync.isOn
                        ? "划线、笔记、读后感、星标、已读和读到的位置会存到 \(connection.service.title)，只有你自己能看到。没有网络时先存在这台设备上，连上后再同步。"
                        : "新的划线、笔记、星标、已读和读到的位置只存在这台设备上，以前同步过的仍在服务上。断开连接后仍会保留，重新连接同一个账号就能看到。")
                }
                .listRowBackground(Color.tone(.soft))
                if let expiry = Installation.expiry {
                    Section {
                        LabeledContent("这个版本可用到", value: expiry.formatted(date: .long, time: .shortened))
                    } footer: {
                        FormWords("到期前接上 Mac 重新安装，直接覆盖，不要先删除 App。")
                    }
                    .listRowBackground(Color.tone(.soft))
                }
                if !connection.isLocal, connection.offline.isPossible, connection.canWrite {
                    Section {
                        if let problem = connection.offline.problem { Text(simplified: problem).foregroundStyle(Color.tone(.warm)) }
                        Toggle("离线保存我自己的文章", isOn: Binding(get: { connection.offline.isOn }, set: connection.offline.turn)).tint(Color.tone(.signal))
                            .disabled(!session.remembers)
                        if connection.offline.isOn {
                            LabeledContent("已保存", value: "\(connection.offline.entries.count) 篇，" + Int64(connection.offline.bytes).formatted(.byteCount(style: .file)))
                        }
                    } footer: {
                        FormWords("打开后，你在这里读过的自己的文章会加密存在这台设备上，没有网络时也能读，不含图片、附件、节目和报告。别人共享给你的不会保存。关闭、断开连接，或联网后得知授权被解除时，会全部删掉。需要先打开下面的「保持连接」。")
                    }
                    .listRowBackground(Color.tone(.soft))
                }
                if !connection.isLocal {
                    Section {
                        Toggle("在这台设备上保持连接", isOn: Binding(get: { session.remembers }, set: session.setRemember))
                            .tint(Color.tone(.control))
                    } footer: {
                        FormWords("打开后，凭据存入这台设备的钥匙串，不会同步到 iCloud。" + (session.librarySync?.isOn == true ? "资料库同步打开着，你自己的文章也存在这台设备的本机资料库里，断开后仍会留下。"
                            : "除了你打开离线保存的文章，手机上只存你自己文章里划线的那几句，和没保存完的修改。") + "关闭时，离线保存的文章会一起删掉。")
                    }
                    .listRowBackground(Color.tone(.soft))
                    Section {
                        if session.hasLibrary { Button("打开本机资料库", action: session.showLibrary) }
                        Button("连接其他服务") { adding = true }
                        Button("断开连接", role: .destructive) { leaving = true }
                    } footer: {
                        FormWords("只有你确认的提交、保存、移到废纸篓、任务操作、你自己的阅读记录和你打开的资料库同步，会改动服务上的资料。版本 \(version)")
                    }
                    .listRowBackground(Color.tone(.soft))
                }
                Section { NavigationLink("开源许可") { LicensesView().solidTop().aboveTabs() } }.listRowBackground(Color.tone(.soft))
            }
            .labeledContentStyle(QuietContent())
            .scrollContentBackground(.hidden)
            .background(Color.tone(.paper))
            .mainPage("我的") { ToolbarItemGroup { } }
            .confirmationDialog("断开 \(connection.service.title)？", isPresented: $leaving, titleVisibility: .visible) {
                Button("断开连接", role: .destructive) { Task { await session.disconnect() } }
            } message: {
                Text("服务会解除这台设备的授权。再次使用时需要重新配对，服务上的资料不受影响。"
                     + (connection.drafts.drafts.isEmpty ? "" : "这台设备上有 \(connection.drafts.drafts.count) 篇没保存的修改，会一起删掉。"))
            }
            .confirmationDialog("删除这台设备上的笔记和进度？", isPresented: $erasing, titleVisibility: .visible) {
                Button(connection.store.problem == nil ? "删除 \(connection.store.noted) 篇的笔记和全部进度" : "删除全部笔记和进度", role: .destructive) { connection.store.erase(); export = nil }
            } message: {
                Text(connection.store.problem == nil ? connection.sync.isOn || connection.isLocal && session.librarySync?.isOn == true && session.connection?.sync.isOn == true
                     ? "只删除这台设备上的。已经同步的仍在服务上，打开文章时会再次显示。还没有同步的不能恢复。" : "删除后不能恢复。需要的话，先导出笔记。服务上的资料不受影响。"
                     : "读不出来的笔记也会删掉，不能恢复。服务上的资料不受影响。")
            }
            .onChange(of: connection.store.stamp) { export = nil }
        }
        .sheet(isPresented: $adding) { AddServiceView().environment(session) }
        .sheet(item: $editor) { EditorView(editor: $0) }
    }

    private var expiry: String {
        Date(timeIntervalSince1970: Double(connection.expires)).formatted(date: .long, time: .omitted)
    }

    private var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    }
}

/// How much the library of this phone holds, and the way to a service.
private struct LibrarySection: View {
    let connection: Connection
    let add: () -> Void
    @Environment(MobileSession.self) private var session
    @State private var size: (count: Int, bytes: Int)?

    var body: some View {
        Section {
            if let size {
                LabeledContent("资料", value: "\(size.count) 篇，" + Int64(size.bytes).formatted(.byteCount(style: .file)))
            }
        } header: {
            FormWords("本机资料库")
        } footer: {
            FormWords(session.librarySync?.isOn == true ? "存在这台设备上，也会随设备备份。没有同步到服务的资料，删除 App 会一起删掉。" : "存在这台设备上，会随设备备份。删除 App 会一起删掉。以前同步到服务的，仍在服务上。")
        }
        .listRowBackground(Color.tone(.soft))
        .task(id: connection.facets.value?.total) { size = await session.librarySize() }
        Section {
            if let service = session.connection {
                Button("切换到 \(service.title)", action: session.showService)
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
                Button("连接 Team 或 Cloud", action: add)
            }
        }
        .listRowBackground(Color.tone(.soft))
    }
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
            .navigationTitle("开源许可").navigationBarTitleDisplayMode(.inline)
            .task {
                let all = Bundle.main.url(forResource: "LICENSES", withExtension: "txt").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
                text = all.range(of: "\nKaTeX").map { String(all[$0.lowerBound...].dropFirst()) } ?? all
            }
    }
}
