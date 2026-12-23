import AppKit
import CoreImage.CIFilterBuiltins
import SparkCore
import SwiftUI

@MainActor
struct ServiceMembers: View {
    let link: ServiceLink

    var body: some View {
        ServiceMembershipPage(link:link)
            .id(Account(endpoint:link.api.endpoint, workspace:link.id, member:link.info.member,
                        service:link.info.service, role:link.info.role, paired:link.info.paired))
    }

    private struct Account: Hashable {
        let endpoint: URL
        let workspace, member, service, role: String
        let paired: Bool
    }
}

@MainActor
private struct ServiceMembershipPage: View {
    @State private var model: ServiceMembership
    @State private var actionTask: Task<Void, Never>?
    // Keep the confirmation target and its presentation in one state transition.
    private struct Dialog: Identifiable {
        let id = UUID()
        let kind: Sheet
        let action: Action?
    }
    @State private var sheet: Dialog?
    @State private var revealedGrantID: String?

    private typealias Role = ServiceMembership.Role
    private typealias Action = ServiceMembership.Action

    private enum Sheet: String, Identifiable {
        case invite, member, guest, device, withdraw, pair, cancelPair, recover
        var id: String { rawValue }
    }

    @State private var selectedRole: Role?

    init(link: ServiceLink) {
        _model = State(initialValue:ServiceMembership(link:link))
    }

    var body: some View {
        VStack(alignment:.leading, spacing:12) {
            header
            if model.canManageDevices {
                if model.loaded {
                    if model.auditOpen { audit }
                    else { roster }
                } else if model.busy || model.message.isEmpty {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("正在读取成员与设备…")
                    }.foregroundStyle(Theme.muted)
                }
            } else {
                Text(model.link.info.paired
                     ? "这是已配对设备。请使用主凭据管理成员与设备。"
                     : "访客仅可阅读明确授权的资料。")
                    .foregroundStyle(Theme.muted)
            }
            if !model.message.isEmpty {
                Text(model.message).foregroundStyle(Theme.muted)
            }
        }
        .frame(maxWidth:.infinity, maxHeight:.infinity, alignment:.topLeading)
        .tint(PaletteSelection.app.value.controlColor)
        .sheet(item:$sheet, onDismiss:clearSelection) { item in dialog(item.kind, action: item.action) }
        .task {
            guard model.canManageDevices else { return }
            await model.refresh()
            var seconds = 0
            while !Task.isCancelled {
                do { try await Task.sleep(for:.seconds(1)) } catch { return }
                model.updateTime()
                seconds += 1
                if seconds.isMultiple(of:model.expectsPhone ? 2 : 5), actionTask == nil {
                    await model.refresh(silent:true)
                }
            }
        }
        .onChange(of:model.loaded) {
            if !model.loaded { closeDialog(); revealedGrantID = nil }
        }
        .onChange(of:model.issued?.id) { revealedGrantID = nil }
        .onChange(of:model.now) {
            if sheet?.kind != .guest, let action = sheet?.action, !model.canPerform(action) { closeDialog() }
        }
        .onDisappear {
            actionTask?.cancel()
            actionTask = nil
            closeDialog()
            model.clear()
            revealedGrantID = nil
        }
    }

    private var header: some View {
        HStack {
            Text(model.auditOpen ? "审计记录" : model.isOwner ? "团队成员" : "成员与设备")
                .font(.title2.bold())
            Spacer()
            if model.busy { ProgressView().controlSize(.small) }
            if model.auditOpen {
                Button("返回成员与设备") { model.closeAudit() }
            } else if model.isOwner && model.loaded {
                Button("查看审计") { run { await model.showAudit() } }.disabled(model.busy)
            }
            if model.canManageDevices {
                Button("刷新") { run { await model.refresh() } }.disabled(model.busy)
            }
        }
    }

    private var roster: some View {
        ScrollView {
            VStack(alignment:.leading, spacing:14) {
                ForEach(model.currentRequests) { request in
                    PairRequestCard(request:request, busy:model.busy) { action in run { await model.perform(action) } }
                }
                if let grant = model.issued {
                    if let link = grant.link { PairingCard(link:link, expires:grant.expires, close:dismissCredential) } else { issued(grant) }
                }
                if model.isOwner {
                    if !model.isSolo {
                        ViewThatFits(in:.horizontal) {
                            HStack(alignment:.top, spacing:24) {
                                memberList.frame(minWidth:340, maxWidth:.infinity, alignment:.leading)
                                memberPermissions.frame(width:224, alignment:.leading)
                            }
                            VStack(alignment:.leading, spacing:14) {
                                memberList
                                memberPermissions
                            }
                        }
                    }
                    HStack {
                        if model.isSolo {
                            Text("当前仅所有者使用").foregroundStyle(Theme.muted)
                        }
                        Spacer()
                        Button("邀请成员") { sheet = Dialog(kind: .invite, action: nil) }.buttonStyle(.borderedProminent)
                    }
                    if model.isSolo {
                        let recoverable = model.members.filter { model.canPerform(.recover($0)) }
                        if !recoverable.isEmpty {
                            DisclosureGroup("恢复已移除成员") {
                                ForEach(recoverable) { member in memberRow(member) }
                            }
                        }
                    }
                    pendingInvitations
                } else {
                    Label(Role.member.scope, systemImage:"person.crop.circle").foregroundStyle(Theme.muted)
                }
                deviceList
            }
            .padding(.trailing, 6)
            .padding(.bottom, 4)
        }
    }

    private var memberList: some View {
        VStack(alignment:.leading, spacing:12) {
            Text("团队成员各有私人空间。此处显示成员身份和访问状态。")
                .foregroundStyle(Theme.muted)
            ForEach(model.members) { member in memberRow(member) }
        }
    }

    private var memberPermissions: some View {
        VStack(alignment:.leading, spacing:12) {
            VStack(alignment:.leading, spacing:4) {
                Text("访客权限").font(.subheadline.bold())
                Text(Role.guest.scope).foregroundStyle(Theme.muted)
            }
            VStack(alignment:.leading, spacing:4) {
                Text("所有者权限").font(.subheadline.bold())
                Text("可管理成员与授权。应用内无法查看或删除其他成员的私人资料。")
                    .foregroundStyle(Theme.muted)
            }
        }
        .font(.callout)
        .fixedSize(horizontal:false, vertical:true)
    }

    private func memberRow(_ member: ServiceMembership.Member) -> some View {
        let mine = member.id == model.link.info.member
        return VStack(spacing:8) {
            HStack(spacing:12) {
                Image(systemName:member.role == .guest ? "person.crop.circle.badge.clock" : "person.crop.circle")
                    .foregroundStyle(PaletteSelection.app.value.signalColor)
                    .frame(width:34, height:34)
                    .background(Theme.soft, in:Circle())
                    .accessibilityHidden(true)
                VStack(alignment:.leading, spacing:3) {
                    Text(member.role.title + (mine ? " · 我" : "")).font(.headline)
                    Text(verbatim:member.id).font(.caption).foregroundStyle(Theme.muted).textSelection(.enabled)
                    if member.expires > 0 {
                        Text("到期 \(date(member.expires))").font(.caption).foregroundStyle(Theme.muted)
                    }
                }
                Spacer()
                if !member.available(at:model.now) {
                    Text(member.expired(at:model.now) ? "已到期" : "已移除").foregroundStyle(Theme.muted)
                    if model.canPerform(.recover(member)) {
                        Button("恢复成员…") { confirm(.recover(member), in:.recover) }.disabled(model.busy)
                    }
                }
                if member.role == .guest {
                    Button("访问详情…") {
                        confirm(.revoke(member), in:.guest)
                        run {
                            guard sheet?.kind == .guest else { return }
                            await model.showGuestAccess(member)
                        }
                    }.disabled(model.busy)
                } else if model.canPerform(.revoke(member)) {
                    Button("移除…") {
                        confirm(.revoke(member), in:.member)
                    }.disabled(model.busy)
                }
            }
            Divider()
        }
    }

    private var pendingInvitations: some View {
        VStack(alignment:.leading, spacing:8) {
            Text("待接受邀请").font(.headline)
            if !model.hasInvitationList {
                Text("此服务版本仅显示本页生成的待接受邀请。").foregroundStyle(Theme.muted)
            }
            if model.currentInvitations.isEmpty {
                Text("暂无待接受邀请").foregroundStyle(Theme.muted)
            }
            ForEach(model.currentInvitations) { invitation in
                HStack {
                    VStack(alignment:.leading, spacing:2) {
                        Text(invitation.title)
                        if let member = invitation.recoveryMember {
                            Text("恢复对象：\(member)").font(.caption).foregroundStyle(Theme.muted)
                        }
                        Text("有效至 \(date(invitation.expires))").font(.caption).foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    Button("撤回…") { confirm(.withdraw(invitation), in:.withdraw) }.disabled(model.busy)
                }
            }
        }
    }

    private var deviceList: some View {
        VStack(alignment:.leading, spacing:8) {
            Divider()
            HStack {
                Text("我的已配对设备").font(.headline)
                Spacer()
                if model.canPerform(.pair) {
                    Button("配对设备") { confirm(.pair, in:.pair) }.disabled(model.busy)
                }
            }
            if let pending = model.pendingPair {
                HStack {
                    Text("配对码有效至 \(date(pending.expires))").foregroundStyle(Theme.muted)
                    Spacer()
                    Button("撤销配对码…") { confirm(.cancelPair(pending.id), in:.cancelPair) }.disabled(model.busy)
                }
            }
            if model.currentDevices.isEmpty { Text("暂无已配对设备").foregroundStyle(Theme.muted) }
            ForEach(model.currentDevices) { device in
                HStack {
                    Label(device.label, systemImage:"laptopcomputer.and.iphone")
                    Spacer()
                    Button("设备详情…") { confirm(.unpair(device), in:.device) }.disabled(model.busy)
                }
            }
        }
    }

    private func issued(_ grant: ServiceMembership.Issued) -> some View {
        let id = grant.id
        let revealed = revealedGrantID == id
        return VStack(alignment:.leading, spacing:8) {
            HStack {
                Text(grant.title).font(.headline)
                Spacer()
                Button(revealed ? "隐藏凭据" : "显示凭据") {
                    if revealed { dismissCredential() }
                    else {
                        run {
                            await model.refresh(silent:true)
                            if !Task.isCancelled, model.issued?.id == id { revealedGrantID = id }
                        }
                    }
                }
                .disabled(model.busy && !revealed)
                Button("关闭") { dismissCredential() }
            }
            Text("限使用一次，有效至 \(date(grant.expires))。").foregroundStyle(Theme.muted)
            if revealed {
                Text(verbatim:grant.code).font(.system(.body, design:.monospaced)).textSelection(.enabled)
            }
        }
        .padding(10)
        .background(Theme.soft, in:RoundedRectangle(cornerRadius:8))
    }

    private func dismissCredential() {
        revealedGrantID = nil
        model.hideCode()
    }

    private var audit: some View {
        ScrollView {
            LazyVStack(alignment:.leading, spacing:8) {
                if model.events.isEmpty { Text("暂无审计记录").foregroundStyle(Theme.muted) }
                ForEach(model.events) { event in
                    VStack(alignment:.leading, spacing:5) {
                        HStack {
                            Text("#\(event.seq) · \(event.actionLabel)").font(.headline)
                            Spacer()
                            Text(event.resultLabel)
                        }
                        Text("操作者 \(event.actorLabel) · 目标 \(event.targetLabel)")
                        Text(date(event.at))
                        Divider()
                    }.font(.caption)
                }
                if model.auditBefore != nil {
                    Button("查看更早记录") { run { await model.loadOlderAudit() } }
                        .disabled(model.busy)
                }
            }.frame(maxWidth:.infinity, alignment:.leading)
        }
    }

    private func dialog(_ item: Sheet, action: Action?) -> some View {
        VStack(alignment:.leading, spacing:16) {
            HStack {
                Text(title(item)).font(.headline)
                Spacer()
                Button { closeDialog() } label: { Image(systemName:"xmark") }
                    .accessibilityLabel("关闭")
                    .keyboardShortcut(.cancelAction)
            }

            if item == .invite {
                inviteOptions
            } else if let action {
                actionDetails(action)
                HStack {
                    Spacer()
                    Button("取消") { closeDialog() }
                    Button(commitTitle(item), role:item == .recover || item == .pair ? nil : .destructive) {
                        submit(action)
                    }.disabled(model.busy || !model.canPerform(action))
                }
            }
        }
        .padding(24)
        .frame(width:490)
        .background(Theme.paper)
    }

    @ViewBuilder private var inviteOptions: some View {
        if let role = selectedRole {
            Text(role.title).font(.headline)
            Text(role.scope).foregroundStyle(Theme.muted)
            Text(role == .guest ? "邀请一天内可用，访客访问也在同一时刻到期。" : "邀请一天内可用，仅可兑换一次。")
                .foregroundStyle(Theme.muted)
            HStack {
                Button("重新选择") { selectedRole = nil }
                Spacer()
                Button("取消") { closeDialog() }
                Button("生成邀请") { submit(.invite(role)) }
                    .buttonStyle(.borderedProminent).disabled(model.busy || !model.canPerform(.invite(role)))
            }
        } else {
            Text("选择邀请身份。接受后才会取得权限。").foregroundStyle(Theme.muted)
            ForEach([Role.member, .guest], id:\.self) { role in
                Button { selectedRole = role } label: {
                    HStack(spacing:12) {
                        Image(systemName:role == .guest ? "books.vertical" : "person.crop.circle")
                            .foregroundStyle(PaletteSelection.app.value.signalColor)
                        VStack(alignment:.leading, spacing:5) {
                            Text(role.title).font(.headline)
                            Text(role.scope).foregroundStyle(Theme.muted)
                        }
                        Spacer()
                        Image(systemName:"chevron.right").foregroundStyle(Theme.muted)
                    }.padding(.vertical,8).contentShape(Rectangle())
                }.buttonStyle(.plain)
                if role == .member { Divider() }
            }
        }
    }

    @ViewBuilder private func actionDetails(_ action: Action) -> some View {
        switch action {
        case .revoke(let member):
            Text(verbatim:member.id).textSelection(.enabled)
            if member.role == .guest {
                guestDetails(model.members.first { $0.id == member.id } ?? member)
                Text("授权不包含其他团队资料、私人笔记或模型处理。提前结束后，已保存的副本无法收回。")
                    .foregroundStyle(Theme.muted)
            } else {
                detailBox("撤销该成员的登录权限、设备授权和共享关系。\n保留该成员的私人空间。")
                Label("已保存的外部副本无法收回。", systemImage:"exclamationmark.triangle")
                    .foregroundStyle(Theme.gold)
            }
        case .recover(let member):
            Text(verbatim:member.id).textSelection(.enabled)
            detailBox("为原成员签发五分钟内有效的一次性恢复码。成员本人需要同时提供移除前的主凭据。")
            Text("恢复后，新主凭据接替旧凭据，原私人空间保留。原有设备与共享授权仍须重新建立。")
                .foregroundStyle(Theme.muted)
        case .unpair(let device):
            detailBox(device.label + (device.expires.map { "\n设备凭据有效至 " + date($0) } ?? ""))
            Text("当前服务提供设备授权信息。同步差异、冲突和传输回执尚不可用。").foregroundStyle(Theme.muted)
            Text("解除配对只影响这台设备，账号和其他设备仍可访问。").foregroundStyle(Theme.muted)
        case .withdraw(let invitation):
            let target = invitation.recoveryMember.map { "\n恢复对象：" + $0 } ?? ""
            detailBox(invitation.title + target + "\n有效至 " + date(invitation.expires))
            Text("撤回后，尚未接受的邀请无法再兑换。").foregroundStyle(Theme.muted)
        case .cancelPair:
            Text("撤销后，尚未兑换的设备配对码会立即失效。")
        case .pair:
            detailBox("签发新配对码后，此账号原有尚未兑换的配对码会立即失效。")
            Text("已配对的设备可继续使用。新配对码五分钟内有效，仅可兑换一次。")
                .foregroundStyle(Theme.muted)
        case .invite, .allow, .deny:
            EmptyView()
        }
    }

    @ViewBuilder private func guestDetails(_ guest: ServiceMembership.Member) -> some View {
        if guest.expires > 0 {
            detailBox("到期时间 \(accessDate(guest.expires))")
        }
        Text("单项授权").font(.subheadline.bold())
        if !guest.available(at:model.now) {
            Text(guest.expired(at:model.now) ? "访问已到期" : "访问已结束")
        } else if let access = model.guestAccess {
            let current = access.items.filter { Double($0.expires) > model.now.timeIntervalSince1970 }
            if current.isEmpty && access.otherCount == 0 {
                Text("暂无有效的单项授权").foregroundStyle(Theme.muted)
            } else {
                ScrollView {
                    LazyVStack(alignment:.leading, spacing:8) {
                        ForEach(current) { grant in
                            VStack(alignment:.leading, spacing:3) {
                                Text(verbatim:grant.title)
                                Text("可查看至 \(accessDate(grant.expires))")
                                    .font(.caption).foregroundStyle(Theme.muted)
                            }
                            .frame(maxWidth:.infinity, alignment:.leading)
                            .padding(10)
                            .background(Theme.sidebar, in:RoundedRectangle(cornerRadius:8))
                        }
                        if access.otherCount > 0 {
                            Text("其他成员授予 \(access.otherCount) 项资料")
                                .foregroundStyle(Theme.muted)
                        }
                    }.frame(maxWidth:.infinity, alignment:.leading)
                }.frame(maxHeight:180)
            }
        } else if model.busy {
            HStack(spacing:8) {
                ProgressView().controlSize(.small)
                Text("正在读取单项授权…").foregroundStyle(Theme.muted)
            }
        } else {
            Text("当前服务未提供授权明细").foregroundStyle(Theme.muted)
        }
    }

    private func accessDate(_ seconds: Int) -> String {
        Date(timeIntervalSince1970:Double(seconds)).formatted(date:.abbreviated, time:.standard)
    }

    private func detailBox(_ text: String) -> some View {
        Text(text).frame(maxWidth:.infinity, alignment:.leading)
            .padding(12).background(Theme.sidebar, in:RoundedRectangle(cornerRadius:8))
    }

    private func title(_ item: Sheet) -> String {
        switch item {
        case .invite: "邀请成员"
        case .member: "移除团队成员？"
        case .guest: "访客访问期限"
        case .device: "设备同步与授权"
        case .withdraw: "撤回邀请？"
        case .pair: "生成设备配对码？"
        case .cancelPair: "撤销配对码？"
        case .recover: "恢复原成员账号？"
        }
    }

    private func commitTitle(_ item: Sheet) -> String {
        switch item {
        case .member: "移除成员"
        case .guest: "提前结束访问"
        case .device: "解除配对"
        case .withdraw: "撤回邀请"
        case .pair: "生成配对码"
        case .cancelPair: "撤销配对码"
        case .recover: "生成恢复码"
        case .invite: "生成邀请"
        }
    }

    private func date(_ seconds: Int) -> String {
        Date(timeIntervalSince1970:Double(seconds)).formatted(date:.abbreviated, time:.shortened)
    }

    private func confirm(_ action: Action, in item: Sheet) {
        sheet = Dialog(kind: item, action: action)
    }

    private func clearSelection() {
        selectedRole = nil
        model.closeGuestAccess()
    }
    private func closeDialog() { sheet = nil; clearSelection() }

    private func submit(_ action: Action) {
        closeDialog()
        run { await model.perform(action) }
    }

    private func run(_ operation: @escaping @MainActor () async -> Void) {
        guard actionTask == nil, !model.busy else { return }
        actionTask = Task { @MainActor in
            await operation()
            if !Task.isCancelled { actionTask = nil }
        }
    }
}

/// Always black on white with the quiet zone included, because cameras need the contrast in every theme.
enum PairingPicture {
    static func make(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "L"
        guard let code = filter.outputImage else { return nil }
        let frame = code.extent.insetBy(dx:-4, dy:-4)
        let image = code.composited(over:CIImage(color:.white).cropped(to:frame))
        guard let picture = CIContext().createCGImage(image, from:frame) else { return nil }
        return NSImage(cgImage:picture, size:NSSize(width:frame.width, height:frame.height))
    }
}

private func pairingTime(_ seconds: Int) -> String {
    Date(timeIntervalSince1970:Double(seconds)).formatted(date:.omitted, time:.shortened)
}

/// Asks whether the phone that scanned the code is the user's own.
struct PairRequestCard: View {
    let request: ServiceMembership.PairRequest
    let busy: Bool
    let answer: (ServiceMembership.Action) -> Void

    var body: some View {
        VStack(alignment:.leading, spacing:8) {
            Text("「\(request.label)」请求配对").font(.headline)
            HStack(alignment:.firstTextBaseline, spacing:8) {
                Text("核对数字")
                Text(verbatim:request.digits).font(.system(.title, design:.monospaced).bold())
                    .accessibilityLabel(request.digits.map(String.init).joined(separator:" "))
            }
            Text("和手机上显示的数字一致才点「允许」。数字不同，或不是你的手机，请点「拒绝」。\(pairingTime(request.expires)) 前有效。")
                .foregroundStyle(Theme.muted).fixedSize(horizontal:false, vertical:true)
            HStack {
                Button("允许") { answer(.allow(request)) }.buttonStyle(.borderedProminent)
                Button("拒绝") { answer(.deny(request)) }
            }.disabled(busy)
        }
        .frame(maxWidth:.infinity, alignment:.leading)
        .padding(12)
        .background(Theme.soft, in:RoundedRectangle(cornerRadius:8))
    }
}

struct PairingCard: View {
    let link: PairingLink
    let expires: Int
    let close: () -> Void

    var body: some View {
        HStack(alignment:.top, spacing:16) {
            if let text = try? link.text(), let picture = PairingPicture.make(text) {
                Image(nsImage:picture).interpolation(.none).resizable()
                    .frame(width:216, height:216)
                    .accessibilityLabel("配对二维码")
            }
            VStack(alignment:.leading, spacing:8) {
                Text("用手机扫码配对").font(.headline)
                Text("先在手机上安装 Spark，再用 Spark 里的扫码或系统相机扫描。" +
                     (link.route.certificate == nil ? "" : "手机要和这台电脑在同一个局域网。"))
                Text("限使用一次，有效至 \(pairingTime(expires))。手机扫码后，要回到这里核对数字并允许。请勿转发或截图留存。")
                    .foregroundStyle(Theme.muted)
                // The fingerprint cannot be checked by hand, so typing is offered only for a public certificate.
                if link.route.certificate == nil, let address = link.route.addresses.first {
                    DisclosureGroup("手动填写") {
                        Text(verbatim:address.absoluteString + "\n" + link.code)
                            .font(.system(.callout, design:.monospaced)).textSelection(.enabled)
                            .frame(maxWidth:.infinity, alignment:.leading)
                    }
                }
                HStack {
                    Button("复制配对信息") {
                        guard let text = try? link.text() else { return }
                        NSPasteboard.general.clearContents()
                        // Clipboard managers leave out items marked as concealed.
                        NSPasteboard.general.setString("", forType:.init("org.nspasteboard.ConcealedType"))
                        NSPasteboard.general.setString(text, forType:.string)
                    }
                    Button("关闭", action:close)
                }
            }
            .fixedSize(horizontal:false, vertical:true)
            .frame(maxWidth:.infinity, alignment:.leading)
        }
        .padding(12)
        .background(Theme.soft, in:RoundedRectangle(cornerRadius:8))
    }
}
