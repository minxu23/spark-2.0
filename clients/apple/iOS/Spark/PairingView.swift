import SparkCore
import SparkMobile
import SwiftUI

/// The steps after a code was read: agree, compare the digits, wait for the computer.
struct PairingView: View {
    @Environment(MobileSession.self) private var session
    @State private var label = UIDevice.current.name
    @State private var remember = false
    @State private var unsaved = 0

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) { content }
                    .frame(maxWidth: 520, alignment: .leading)
                    .padding(21)
                    .frame(maxWidth: .infinity)
            }
            .foregroundStyle(Color.tone(.ink))
            .background(Color.tone(.paper))
            .smallTitle("配对")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(closes ? "关闭" : "取消") { session.cancelPairing() }
                }
            }
        }
        // A swipe must not withdraw a request by accident.
        .interactiveDismissDisabled(!closes)
        .onAppear { (remember, unsaved) = (session.hasSavedDevice, session.unsaved) }
    }

    private var closes: Bool {
        if case .failed = session.pairing { true } else { false }
    }

    @ViewBuilder private var content: some View {
        switch session.pairing {
        case .confirm(let link):
            confirmation(link)
            Button("配对") { session.confirmPairing(label: label, remember: remember) }.buttonStyle(PrimaryButton())
        case .sending:
            HStack(spacing: 10) { ProgressView(); Text("正在联系电脑或服务…") }
        case .uncertain(_, let message):
            Note(text: message)
            Button("重试") { session.confirmPairing(label: label, remember: remember) }.buttonStyle(PrimaryButton())
        case .waiting(let status):
            waiting(status)
        case .failed(let message):
            Text("没有完成配对").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text(simplified: message)
            Button("知道了") { session.cancelPairing() }.buttonStyle(PrimaryButton())
        case nil:
            EmptyView()
        }
    }

    @ViewBuilder private func confirmation(_ link: PairingLink) -> some View {
        Text(link.service == .personal ? "和这台 Mac 同步？" : "连接 \(link.service.title)？").font(.title2.bold()).accessibilityAddTraits(.isHeader)
        VStack(alignment: .leading, spacing: 12) {
            row("地址", link.route.addresses.map { $0.host() ?? "" }.joined(separator: "\n"))
            row("证书", link.route.certificate == nil ? "由系统核对的公开证书" : "只接受二维码写明的那一张")
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.tone(.soft), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        VStack(alignment: .leading, spacing: 6) {
            Text("设备名").font(.meta).foregroundStyle(Color.tone(.muted))
            TextField("设备名", text: $label)
                .padding(.horizontal, 12).frame(minHeight: 44)
                .background(Color.tone(.soft), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            Text("电脑上会显示这个名字。").font(.meta).foregroundStyle(Color.tone(.muted))
        }
        if link.service == .personal { aboutMac } else { aboutService }
    }

    @ViewBuilder private var aboutMac: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Mac 资料库里的文章、划线和笔记会存进这台设备。第一次可能有几千篇，请连着无线网络，让 Spark 开着。")
            Text("这台设备上改过的正文、删掉的文章和你自己的笔记都不会被覆盖。Mac 上删除的文章会移到这里的废纸篓。")
            Text("已经连接的 Team 或 Cloud 不受影响。").foregroundStyle(Color.tone(.muted))
        }
        .fixedSize(horizontal: false, vertical: true)
        if session.mac?.isPaired == true { Note(text: "配对成功后，会断开现在同步的「\(session.mac?.name ?? "")」。") }
    }

    @ViewBuilder private var aboutService: some View {
        Toggle(isOn: $remember) {
            VStack(alignment: .leading, spacing: 2) {
                Text("在这台设备上保持连接")
                Text("凭据存入这台设备的钥匙串，30 天内有效。不打开时，退出 App 后需要重新配对，已离线保存的文章也会删掉。")
                    .font(.meta).foregroundStyle(Color.tone(.muted))
            }
        }
        .toggleStyle(.palette)
        if let current = session.connection {
            Note(text: "配对成功后，会断开现在的 \(current.service.title)。")
        }
        if unsaved > 0 {
            Note(text: "这台设备上有 \(unsaved) 篇没保存的修改。配对同一个账号会保留，换成别的账号或工作空间会全部删掉，不能恢复。")
        }
    }

    private func row(_ name: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name).font(.meta).foregroundStyle(Color.tone(.muted))
            Text(value)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func waiting(_ status: PairingStatus) -> some View {
        Text("核对数字").font(.title2.bold()).accessibilityAddTraits(.isHeader)
        Text(verbatim: status.digits ?? "")
            .font(.system(size: 56, weight: .bold, design: .monospaced))
            .frame(maxWidth: .infinity).padding(.vertical, 12)
            .background(Color.tone(.soft), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .accessibilityLabel((status.digits ?? "").map(String.init).joined(separator: " "))
        Text("到电脑上确认显示的数字和这里一致，再点「允许」。数字不同就点「拒绝」。")
        HStack(spacing: 10) {
            ProgressView()
            Text("\(Date(timeIntervalSince1970: Double(status.expires)).formatted(date: .omitted, time: .shortened)) 前有效")
                .foregroundStyle(Color.tone(.muted))
        }
    }
}

extension Connection {
    /// The place that the person reads.
    var title: String { isLocal ? "本机资料库" : service.title }
}

extension ServiceMode {
    var title: String {
        switch self {
        case .team: "Spark Team"
        case .cloud: "Spark Cloud"
        case .personal: "我的 Mac"
        }
    }
}
