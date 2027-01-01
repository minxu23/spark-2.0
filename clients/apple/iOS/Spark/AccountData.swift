import SparkCore
import SparkMobile
import SwiftUI

struct AccountMacView: View {
    let mac: MacSync?
    let pair: () -> Void
    @StudyLanguage private var t

    var body: some View {
        AccountPage(t("我的 Mac", "My Mac")) {
            if let mac {
                if let problem = mac.problem { Text(simplified: problem).foregroundStyle(Color.tone(.warm)) }
                AccountNote(t("在 Mac 的 Spark「我的 → 资料与同步」打开「同步到手机和平板」，然后扫描那里的二维码。",
                              "In Spark on Mac, open My Library → Library and Sync, turn on sync to phones and tablets, then scan the QR code."))
                Button(t("和我的 Mac 同步", "Sync with my Mac"), action: pair)
                    .buttonStyle(PrimaryButton())
                    .accessibilityIdentifier("spark.mine.mac.pair")
            } else {
                AccountNote(t("这台设备无法启用 Mac 同步。", "Mac sync is unavailable on this device."))
            }
        }
    }
}

struct AccountServiceView: View {
    let pair: () -> Void
    @StudyLanguage private var t
    @Environment(MobileSession.self) private var session

    var body: some View {
        AccountPage(t("Team / Cloud", "Team / Cloud")) {
            if let service = session.connection {
                details(service)
            } else {
                disconnected
            }
        }
    }

    private func details(_ service: Connection) -> some View {
        AccountServiceDetails(service: service, pair: pair)
    }

    @ViewBuilder private var disconnected: some View {
        if session.restoring {
            ProgressView(t("正在连接上次的服务…", "Reconnecting to the last service…"))
        } else if let problem = session.restoreProblem {
            AccountNotice(text: problem) {
                Button(t("重新连接", "Reconnect"), action: session.restore).buttonStyle(RoomyButton())
                GiveUpButton().buttonStyle(RoomyButton())
            }
        } else if session.isExpired {
            AccountNotice(text: t("上次的服务授权已到期。重新配对后可以继续使用，也可以只使用本机资料库。",
                                  "Access to the previous service expired. Pair again to use it, or continue with your on-device library.")) {
                GiveUpButton().buttonStyle(RoomyButton())
            }
        }
        AccountNote(t("在 Mac 或网页版生成配对信息，可扫描二维码、粘贴或手动填写。",
                      "Create a pairing code in Spark on Mac or the web. You can scan, paste or enter the pairing information."))
        Button(t("连接 Team 或 Cloud", "Connect Team or Cloud"), action: pair)
            .buttonStyle(PrimaryButton())
            .accessibilityIdentifier("spark.mine.service.pair")
    }

    static func expiry(_ connection: Connection) -> String {
        Date(timeIntervalSince1970: Double(connection.expires)).formatted(date: .long, time: .omitted)
    }
}

/// A service can also be active behind the local library. Keep its identity and permissions bound to its own connection.
private struct AccountServiceDetails: View {
    let service: Connection
    let pair: () -> Void
    @StudyLanguage private var t
    @Environment(MobileSession.self) private var session
    @State private var leaving = false

    var body: some View {
        Group {
            AccountGroup(t("已连接的服务", "Connected service")) {
                AccountRow(label: t("服务", "Service"), value: service.service.title)
                AccountRow(label: t("地址", "Address"), value: service.route.addresses.first?.host())
                AccountRow(label: t("工作空间", "Workspace"), value: String(service.info.workspace.prefix(8)))
                AccountRow(label: t("身份", "Role"), value: role)
                AccountRow(label: t("授权到期", "Access expires"), value: AccountServiceView.expiry(service))
                NavigationLink {
                    AccountProgressView(connection: service, showList: nil).pageBar()
                } label: {
                    AccountRow(label: t("服务的笔记与进度", "Service notes and progress"), icon: "note.text", chevron: true)
                }
                .buttonStyle(.plain)
            }
            if service.offline.isPossible, service.canWrite {
                AccountGroup {
                    if let problem = service.offline.problem { AccountNote(problem).padding(.vertical, 8) }
                    Toggle(t("离线保存我自己的文章", "Save my articles for offline reading"),
                           isOn: Binding(get: { service.offline.isOn }, set: service.offline.turn))
                        .toggleStyle(.palette).frame(minHeight: 51).disabled(!session.remembers)
                    if service.offline.isOn {
                        let size = Int64(service.offline.bytes).formatted(.byteCount(style: .file))
                        AccountRow(label: t("已保存", "Saved"),
                                   value: t("\(service.offline.entries.count.formatted()) 篇 · \(size)",
                                            "\(service.offline.entries.count.formatted()) items · \(size)"))
                    }
                }
                AccountNote(t("需要先开启「保持连接」。这台设备会加密保存读过的自己的文章，不含图片、附件、节目和报告。关闭离线保存、断开连接或撤权后，离线副本会被清除。",
                              "Keep the connection first. This device encrypts offline copies of your own articles. Images, attachments, episodes and reports are excluded. Turning off offline storage, disconnecting or revoking access clears the copies."))
            }
            AccountGroup {
                Toggle(t("在这台设备上保持连接", "Keep connected on this device"),
                       isOn: Binding(get: { session.remembers }, set: session.setRemember))
                    .toggleStyle(.palette).frame(minHeight: 51)
            }
            AccountNote(t("凭据留在这台设备的钥匙串，不同步到 iCloud。关闭时会清除离线保存的文章。",
                          "Credentials stay in this device’s Keychain without iCloud sync. Turning this off clears offline articles."))
            AccountGroup {
                if session.showsLocal {
                    Button(t("切换到 \(service.title)", "Switch to \(service.title)"), action: session.showService)
                        .buttonStyle(RoomyButton()).frame(minHeight: 51)
                } else if session.hasLibrary {
                    Button(t("打开本机资料库", "Open on-device library"), action: session.showLibrary)
                        .buttonStyle(RoomyButton()).frame(minHeight: 51)
                }
                Button(t("连接其他服务", "Connect another service"), action: pair)
                    .buttonStyle(RoomyButton()).frame(minHeight: 51)
                Button(t("断开连接", "Disconnect"), role: .destructive) { leaving = true }
                    .buttonStyle(RoomyButton()).frame(minHeight: 51)
                    .confirmationDialog(t("断开 \(service.service.title)？", "Disconnect from \(service.service.title)?"),
                                        isPresented: $leaving, titleVisibility: .visible) {
                        Button(t("断开连接", "Disconnect"), role: .destructive) {
                            guard session.connection === service else { return }
                            Task { await session.disconnect() }
                        }
                    } message: {
                        Text(disconnectMessage)
                    }
            }
        }
        .id(service.id)
    }

    private var role: String {
        switch service.info.parsedRole {
        case .owner: t("所有者", "Owner")
        case .member: t("成员", "Member")
        case .guest: t("访客", "Guest")
        case nil: service.info.role
        }
    }

    private var disconnectMessage: String {
        let count = service.drafts.drafts.count
        let base = t("服务会解除这台设备的授权。再次使用需要重新配对，服务上的资料不受影响。",
                     "The service revokes access for this device. You can pair again later. Materials on the service will remain.")
        return count == 0 ? base : base + t(" 这台设备上有 \(count.formatted()) 篇没保存的修改，会一起删掉。",
                                           " This will discard unsaved edits to \(count.formatted()) items on this device.")
    }
}

struct AccountProgressView: View {
    let connection: Connection
    let showList: ((ShelfFilter.Collected) -> Void)?
    @StudyLanguage private var t
    @Environment(MobileSession.self) private var session

    var body: some View {
        AccountPage(t("笔记与进度", "Notes and progress")) {
            AccountGroup {
                if let showList {
                    Button { showList(.notes) } label: {
                        AccountRow(label: t("有笔记的文章", "Articles with notes"), icon: "note.text",
                                   value: connection.store.noted.formatted(), chevron: true)
                    }.buttonStyle(.plain)
                    Button { showList(.recent) } label: {
                        AccountRow(label: t("最近阅读", "Recent reading"), icon: "clock",
                                   value: connection.opened.count.formatted(), chevron: true)
                    }.buttonStyle(.plain)
                } else {
                    AccountRow(label: t("有笔记的文章", "Articles with notes"), icon: "note.text",
                               value: connection.store.noted.formatted())
                }
                AccountExportButton(connection: connection)
            }
            if connection.sync.isPossible {
                AccountGroup {
                    Toggle(t("在我的设备之间同步", "Sync across my devices"),
                           isOn: Binding(get: { connection.sync.isOn }, set: connection.sync.turn))
                        .toggleStyle(.palette).frame(minHeight: 51)
                    if connection.sync.isOn, connection.sync.waiting > 0 {
                        AccountRow(label: t("还没有同步", "Waiting to sync"), value: connection.sync.waiting.formatted())
                    }
                }
            }
            if let problem = connection.store.problem ?? connection.sync.problem {
                Text(simplified: problem).font(.footnote).foregroundStyle(Color.tone(.warm))
            }
            AccountGroup {
                NavigationLink {
                    Group {
                        if connection.isLocal { AccountDeviceView(connection: connection) }
                        else { AccountReadingRecordsView(connection: connection) }
                    }.pageBar()
                } label: {
                    AccountRow(label: t("管理本机记录", "Manage on-device records"), icon: "internaldrive", chevron: true)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("spark.mine.progress.records")
            }
            AccountNote(explanation)
        }
        .task(id: connection.store.stamp) {
            if showList != nil { await connection.loadOpened() }
        }
    }

    private var explanation: String {
        if connection.isLocal {
            if session.librarySync?.isOn == true, session.connection?.sync.isOn == true {
                return t("已同步资料的笔记、星标和阅读进度也会同步，只有你自己能看到。",
                         "Notes, stars and reading progress for synced materials are also synced privately.")
            }
            return t("新的笔记、星标和阅读进度保存在这台设备上。以前同步过的记录仍在服务上。",
                     "New notes, stars and reading progress stay on this device. Earlier synced records remain on the service.")
        }
        return connection.sync.isOn
            ? t("笔记、星标和阅读进度会私下同步到 \(connection.service.title)。离线时先保存在这台设备上。",
                "Notes, stars and reading progress sync privately to \(connection.service.title). Offline changes stay here until you reconnect.")
            : t("新记录仅保存在这台设备上。以前同步过的仍在服务上，重新连接同一个账号即可查看。",
                "New records stay on this device. Reconnect to the same account to see records already synced to the service.")
    }
}

struct AccountDeviceView: View {
    let connection: Connection
    @StudyLanguage private var t
    @Environment(MobileSession.self) private var session
    @State private var size: (count: Int, bytes: Int)?
    @State private var checked = false

    var body: some View {
        AccountPage(t("本机数据", "On-device data")) {
            AccountGroup {
                if let size {
                    AccountRow(label: t("本机资料", "On-device materials"), value: size.count.formatted())
                    AccountRow(label: t("占用空间", "Storage used"), value: Int64(size.bytes).formatted(.byteCount(style: .file)))
                } else if checked {
                    AccountRow(label: t("本机资料", "On-device materials"), value: t("暂时无法读取", "Temporarily unavailable"))
                } else {
                    ProgressView().frame(minHeight: 51)
                }
                if let local = session.local {
                    AccountRow(label: t("有笔记的文章", "Articles with notes"), value: local.store.noted.formatted())
                }
                if session.connection != nil {
                    NavigationLink {
                        LibrarySyncView().pageBar()
                    } label: {
                        AccountRow(label: t("资料库同步", "Library sync"), icon: "arrow.triangle.2.circlepath",
                                   value: syncStatus, chevron: true)
                    }.buttonStyle(.plain)
                }
            }
            AccountNote(t("本机资料可随设备备份。删除 App 会清除本机副本，已同步的资料仍在服务上。",
                          "On-device materials are included in device backups. Deleting the app removes local copies. Synced materials remain on the service."))
            if connection.isLocal {
                AccountGroup(t("备份与清理", "Backup and cleanup")) {
                    AccountExportButton(connection: connection)
                    AccountEraseButton(connection: connection)
                }
            } else {
                Button(t("打开本机资料库", "Open on-device library"), action: session.showLibrary)
                    .buttonStyle(RoomyButton())
            }
        }
        .task(id: session.local?.facets.value?.total) {
            let measured = await session.librarySize()
            guard !Task.isCancelled else { return }
            size = measured
            checked = true
        }
    }

    private var syncStatus: String {
        guard let sync = session.librarySync, sync.isPossible else { return t("不可用", "Unavailable") }
        return sync.isOn ? t("开启", "On") : t("关闭", "Off")
    }
}

private struct AccountReadingRecordsView: View {
    let connection: Connection
    @StudyLanguage private var t

    var body: some View {
        AccountPage(t("管理本机记录", "Manage on-device records")) {
            AccountGroup {
                AccountExportButton(connection: connection)
                AccountEraseButton(connection: connection)
            }
        }
        .id(connection.id)
    }
}

private struct AccountExportButton: View {
    let connection: Connection
    @StudyLanguage private var t
    @State private var export: String?
    @State private var exporting: Task<Void, Never>?

    private var label: String { t("导出笔记", "Export notes") }

    var body: some View {
        Group {
            if let export {
                ShareLink(item: export, preview: SharePreview(t("Spark 笔记", "Spark notes"))) {
                    AccountRow(label: label, icon: "square.and.arrow.up", chevron: true)
                }
            } else {
                Button(action: prepare) {
                    AccountRow(label: exporting == nil ? label : t("正在准备笔记…", "Preparing notes…"),
                               icon: "square.and.arrow.up", chevron: true)
                }
                .disabled(connection.store.noted == 0 || exporting != nil)
                .opacity(connection.store.noted == 0 ? 0.55 : 1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("spark.mine.notes.export")
        .onChange(of: connection.store.stamp) { invalidate() }
        .onDisappear { invalidate() }
    }

    private func prepare() {
        exporting = Task {
            let result = await connection.exportNotes()
            guard !Task.isCancelled else { return }
            export = result.isEmpty ? nil : result
            exporting = nil
        }
    }

    private func invalidate() {
        exporting?.cancel()
        exporting = nil
        export = nil
    }
}

private struct AccountEraseButton: View {
    let connection: Connection
    @StudyLanguage private var t
    @Environment(MobileSession.self) private var session
    @State private var erasing = false

    var body: some View {
        Button(t("删除这台设备上的笔记和进度", "Delete notes and progress on this device"), role: .destructive) { erasing = true }
            .buttonStyle(RoomyButton()).frame(minHeight: 51)
            .disabled(connection.store.isEmpty && connection.store.problem == nil)
            .accessibilityIdentifier("spark.mine.notes.erase")
            .confirmationDialog(t("删除这台设备上的笔记和进度？", "Delete notes and progress on this device?"),
                                isPresented: $erasing, titleVisibility: .visible) {
                Button(t("删除本机笔记和进度", "Delete on-device notes and progress"), role: .destructive) { connection.store.erase() }
            } message: {
                Text(message)
            }
    }

    private var message: String {
        if connection.store.problem != nil {
            return t("读不出来的笔记也会删掉，不能恢复。服务上的资料不受影响。",
                     "Unreadable notes will also be deleted permanently. Materials on the service will remain.")
        }
        if connection.sync.isOn || (connection.isLocal && session.librarySync?.isOn == true && session.connection?.sync.isOn == true) {
            return t("只删除这台设备上的记录。已同步的仍在服务上，打开文章时会再次显示。未同步的不能恢复。",
                     "Synced records remain on the service and reappear when an article is opened. Unsynced records cannot be recovered.")
        }
        return t("删除后不能恢复。可先导出笔记。服务上的资料不受影响。",
                 "Deleted records cannot be recovered. You can export notes first. Materials on the service will remain.")
    }
}
