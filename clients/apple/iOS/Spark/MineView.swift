import SparkCore
import SparkMobile
import SwiftUI

struct MineView: View {
    let connection: Connection
    @Environment(MobileSession.self) private var session
    @State private var adding = false
    @State private var leaving = false

    var body: some View {
        NavigationStack {
            Form {
                if let notice = session.notice {
                    Section { Text(simplified: notice) }.listRowBackground(Color(.soft))
                }
                if connection.expiresSoon() {
                    Section {
                        Text("这台设备的授权将在 \(expiry)到期。请在到期前重新配对。").foregroundStyle(Color(.warm))
                        Button("重新配对") { adding = true }
                    }
                    .listRowBackground(Color(.soft))
                }
                Section("已连接的服务") {
                    LabeledContent("服务", value: connection.service.title)
                    LabeledContent("地址", value: connection.route.addresses.first?.host() ?? "")
                    LabeledContent("工作空间", value: String(connection.info.workspace.prefix(8)))
                    LabeledContent("身份", value: connection.info.parsedRole?.title ?? connection.info.role)
                    LabeledContent("授权到期", value: expiry)
                }
                .listRowBackground(Color(.soft))
                if connection.hasTasks {
                    Section { NavigationLink { TasksView(connection: connection) } label: { Label("任务中心", image: "Tasks") } }
                        .listRowBackground(Color(.soft))
                }
                if let expiry = Installation.expiry {
                    Section {
                        LabeledContent("这个版本可用到", value: expiry.formatted(date: .long, time: .shortened))
                    } footer: {
                        Text("到期前接上 Mac 重新安装，直接覆盖，不要先删除 App。")
                    }
                    .listRowBackground(Color(.soft))
                }
                Section {
                    Toggle("在这台设备上保持连接", isOn: Binding(get: { session.remembers }, set: session.setRemember))
                        .tint(Color(.control))
                } footer: {
                    Text("打开后，凭据存入这台设备的钥匙串，不会同步到 iCloud。文章不会保存在手机上。")
                }
                .listRowBackground(Color(.soft))
                Section {
                    Button("连接其他服务") { adding = true }
                    Button("断开连接", role: .destructive) { leaving = true }
                } footer: {
                    Text("这个版本只能阅读。版本 \(version)")
                }
                .listRowBackground(Color(.soft))
            }
            .scrollContentBackground(.hidden)
            .background(Color(.paper))
            .navigationTitle("我的")
            .confirmationDialog("断开 \(connection.service.title)？", isPresented: $leaving, titleVisibility: .visible) {
                Button("断开连接", role: .destructive) { Task { await session.disconnect() } }
            } message: {
                Text("服务会解除这台设备的授权。再次使用时需要重新配对，服务上的资料不受影响。")
            }
        }
        .sheet(isPresented: $adding) { AddServiceView().environment(session) }
    }

    private var expiry: String {
        Date(timeIntervalSince1970: Double(connection.expires)).formatted(date: .long, time: .omitted)
    }

    private var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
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
