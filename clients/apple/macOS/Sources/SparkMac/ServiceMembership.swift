import Foundation
import Observation
import Security
import SparkCore

extension ServiceConnection {
    struct RecoveredMember: Decodable, Sendable {
        let id, token: String
    }

    static func makeRecoveryCredential() throws -> String {
        var bytes = [UInt8](repeating:0, count:32)
        let status = bytes.withUnsafeMutableBytes { buffer in
            guard let base = buffer.baseAddress else { return errSecAllocate }
            return SecRandomCopyBytes(kSecRandomDefault, buffer.count, base)
        }
        guard status == errSecSuccess else { throw Failure(code:500) }
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of:"+", with:"-")
            .replacingOccurrences(of:"/", with:"_")
            .replacingOccurrences(of:"=", with:"")
    }

    func recoverMember(invitation: String, next: String? = nil) async throws -> RecoveredMember {
        guard invitation.wholeMatch(of: /[a-zA-Z0-9_-]{32,128}/) != nil else { throw Failure(code:400) }
        var payload = ["invitation":invitation]
        if let next { payload["next"] = next }
        return try await call("recover_join", payload)
    }

    // A transport or decoding failure can follow a committed credential replacement.
    // Check the preselected replacement exactly once before reporting an uncertain outcome.
    func completeMemberRecovery(invitation: String, next: String, replacement: ServiceConnection) async throws -> Info? {
        guard replacement.endpoint == endpoint else { throw Failure(code:400) }
        var memberID: String?
        do {
            let receipt = try await recoverMember(invitation:invitation, next:next)
            guard receipt.token == next, !receipt.id.isEmpty else { return nil }
            memberID = receipt.id
        } catch let failure as Failure where (400..<500).contains(failure.code) && failure.code != 408 {
            throw failure
        } catch {
            try Task.checkCancellation()
        }
        let info = try? await replacement.capabilities()
        try Task.checkCancellation()
        guard let info, info.role == "member", !info.paired,
              memberID.map({ $0 == info.member }) ?? true else { return nil }
        return info
    }

    /// Accepts an invitation with a credential chosen beforehand, so that a lost reply does not waste the invitation.
    /// Pass `again` when the same invitation and credential were already sent once.
    func acceptInvitation(next: String, again: Bool) async throws -> String {
        do {
            // An older service ignores the chosen credential and names its own.
            let key: Credential = try await call("join", ["next":next])
            return key.token
        } catch {
            try Task.checkCancellation()
            let code = (error as? Failure)?.code
            // A plain refusal of a first attempt means that nobody joined.
            if let code, (400..<500).contains(code), code != 408, !(again && [403, 409].contains(code)) { throw error }
            let chosen = try ServiceConnection(address:endpoint.absoluteString, token:next, transport:transport)
            do {
                _ = try await chosen.capabilities()
            } catch let refusal as Failure where [401, 403].contains(refusal.code) {
                throw error
            }
            // Any other failure of this question leaves the outcome unknown, so it is passed on as it is.
            return next
        }
    }

    struct PairedDevice: Decodable, Sendable {
        let token: String
        // Only a code that needs confirmation answers with these.
        let state, digits: String?
        let expires: Int?
    }
}

@MainActor @Observable
final class ServiceMembership {
    enum Role: String, Decodable, Sendable {
        case owner, member, guest

        var title: String {
            switch self {
            case .owner: "所有者"
            case .member: "团队成员"
            case .guest: "访客"
            }
        }

        var scope: String {
            switch self {
            case .owner: "管理成员、访客和自己的设备。"
            case .member: "拥有独立私人空间，可访问团队共享资料。"
            case .guest: "仅可阅读单独授权的资料，接受邀请时没有资料授权。"
            }
        }
    }

    struct Member: Decodable, Identifiable, Equatable, Sendable {
        let id: String
        let role: Role
        let active, expires: Int
        var rev: Int? = nil

        var managementPayload: [String: Any] {
            var payload: [String: Any] = ["id": id]
            if let rev { payload["rev"] = rev }
            return payload
        }

        func expired(at date: Date) -> Bool { expires > 0 && Double(expires) <= date.timeIntervalSince1970 }
        func available(at date: Date) -> Bool { active != 0 && !expired(at:date) }
    }

    struct Device: Decodable, Identifiable, Equatable, Sendable {
        let id, label: String
        let expires: Int?
    }

    /// A phone that scanned the code and waits for this account's answer.
    struct PairRequest: Decodable, Identifiable, Equatable, Sendable {
        let id, label, digits: String
        let expires: Int
    }

    private struct DevicePage: Decodable, Sendable {
        let items: [Device]
        let requests: [PairRequest]?
    }

    struct Invitation: Decodable, Identifiable, Equatable, Sendable {
        let id: String
        let role: Role
        let expires: Int
        let recoveryMember: String?

        var title: String { recoveryMember == nil ? role.title + "邀请" : "成员恢复邀请" }

        private enum CodingKeys: String, CodingKey {
            case id, role, expires
            case recoveryMember = "recovery_member"
        }
    }

    struct Grant: Decodable, Sendable {
        let id: String
        let pairing, invitation: String?
        let expires: Int?
        // Services released before phone pairing omit these.
        var confirm: Bool? = nil
        var at: [String]? = nil
        var cert: String? = nil
    }

    struct Receipt: Decodable, Sendable {
        let revoked, withdrawn: Bool?
    }

    struct AuditPage: Decodable, Sendable {
        let events: [Event]
        let next: Int?
    }

    struct GuestAccess: Decodable, Sendable {
        let items: [GuestGrant]
        let otherCount: Int

        private enum CodingKeys: String, CodingKey {
            case items
            case otherCount = "other_count"
        }
    }

    struct GuestGrant: Decodable, Identifiable, Sendable {
        let id, title: String
        let expires: Int
    }

    struct Event: Decodable, Identifiable, Sendable {
        let seq: Int
        let actor, action, target: String
        let at: Int
        let result: String?
        var id: Int { seq }

        var resultLabel: String {
            switch result {
            case "success": "成功"
            case "denied": action == "guest_expired" ? "拒绝访问（已到期）" : "拒绝"
            case "failed": "失败"
            case nil: action == "failed" ? "失败" : "未记录（旧版）"
            default: "未知"
            }
        }

        // Membership events carry service IDs. Legacy targets can be fingerprints,
        // and document/task events need not expose their original targets here.
        private static func displayID(_ value: String, allowsOwner: Bool = true) -> String {
            if (allowsOwner && value == "owner") || value.wholeMatch(of: /(?:legacy-)?[0-9a-f]{32}/) != nil { return value }
            return "—"
        }

        var actorLabel: String { Self.displayID(actor) }

        var targetLabel: String {
            guard Self.membershipActions.contains(action) else { return "—" }
            if action == "invite", let role = Role(rawValue:target), role != .owner { return role.title }
            return Self.displayID(target, allowsOwner:action != "pair_superseded")
        }

        var actionLabel: String {
            switch action {
            case "invite": "创建邀请"
            case "invitations": "查看邀请"
            case "withdraw": "撤回邀请"
            case "join": "接受邀请"
            case "recover_member": "签发恢复邀请"
            case "recover_join": "恢复成员账号"
            case "revoke": "撤销成员访问"
            case "rotate": "轮换主凭据"
            case "pair": "创建配对码"
            case "pair_superseded": "旧配对码作废"
            case "redeem", "paired": "兑换配对码"
            case "pair_request": "手机请求配对"
            case "pair_allow": "允许配对"
            case "pair_deny": "拒绝配对"
            case "pair_leave": "设备自行断开"
            case "unpair": "解除配对"
            case "guest_expired": "访客到期"
            case "audit": "查看审计"
            case "guest_access": "查看访客授权"
            case "members": "查看成员"
            case "devices": "查看设备"
            case "put": "保存资料"
            case "archive": "归档资料"
            case "restore": "恢复资料"
            case "share_private", "share_team", "share_member": "变更共享"
            case "submit", "retry", "collect", "summarize", "cancel", "cancelled", "done", "failed": "处理任务"
            default: "其他操作"
            }
        }

        private static let membershipActions: Set<String> = [
            "invite", "invitations", "withdraw", "join", "recover_member", "recover_join",
            "revoke", "rotate", "pair", "pair_superseded", "redeem", "paired", "unpair", "guest_expired",
            "pair_request", "pair_allow", "pair_deny", "pair_leave",
            "audit", "members", "devices", "guest_access"
        ]
    }

    enum Action: Equatable {
        case invite(Role), pair, withdraw(Invitation), unpair(Device), cancelPair(String)
        case allow(PairRequest), deny(PairRequest)
        case revoke(Member), recover(Member)
    }

    struct Issued {
        let id: String
        let code: String
        var expires: Int
        let title: String
        let pairing: Bool
        /// The text of the QR code. Services without phone pairing only give the code.
        var link: PairingLink? = nil
    }

    let link: ServiceLink
    var role: Role? { Role(rawValue:link.info.role) }
    var canManageDevices: Bool { !link.info.paired && (role == .owner || role == .member) }
    var isOwner: Bool { canManageDevices && role == .owner }
    private(set) var members = [Member]()
    private(set) var devices = [Device]()
    private(set) var invitations = [Invitation]()
    private(set) var events = [Event]()
    private(set) var auditBefore: Int?
    private(set) var guestAccess: GuestAccess?
    private var guestAccessID: String?
    private(set) var issued: Issued?
    private(set) var pendingPair: (id: String, expires: Int)?
    private(set) var requests = [PairRequest]()
    private(set) var now = Date()
    private(set) var loaded = false
    private(set) var busy = false
    private(set) var auditOpen = false
    private(set) var hasInvitationList = false
    private(set) var message = ""
    private var legacyInvitations = [Invitation]()
    private var generation = UUID()

    init(link: ServiceLink) { self.link = link }

    var isSolo: Bool {
        isOwner && members.contains { $0.id == link.info.member && $0.role == .owner && $0.available(at:now) }
            && !members.contains { $0.id != link.info.member && $0.available(at:now) }
    }

    var currentDevices: [Device] {
        devices.filter { $0.expires.map { Double($0) > now.timeIntervalSince1970 } ?? true }
    }

    var currentRequests: [PairRequest] {
        requests.filter { Double($0.expires) > now.timeIntervalSince1970 }
    }

    /// Someone may be holding a phone, so look for changes more often.
    var expectsPhone: Bool { pendingPair != nil || !currentRequests.isEmpty }

    var currentInvitations: [Invitation] {
        invitations.filter { Double($0.expires) > now.timeIntervalSince1970 }
    }

    func updateTime(_ date: Date = Date()) {
        now = date
        if let issued, Double(issued.expires) <= date.timeIntervalSince1970 { hideCode() }
        if let pendingPair, Double(pendingPair.expires) <= date.timeIntervalSince1970 { self.pendingPair = nil }
        legacyInvitations.removeAll { Double($0.expires) <= date.timeIntervalSince1970 }
    }

    func hideCode() { issued = nil }

    func clear() {
        generation = UUID()
        reset()
        legacyInvitations = []
        busy = false
        message = ""
    }

    private func reset() {
        loaded = false
        devices = []; requests = []; members = []; invitations = []
        closeAudit()
        closeGuestAccess()
        hasInvitationList = false; issued = nil; pendingPair = nil
    }

    func canPerform(_ action: Action) -> Bool {
        guard loaded, canManageDevices else { return false }
        switch action {
        case .pair: return true
        case .invite(let role): return isOwner && role != .owner
        case .withdraw(let invitation): return isOwner && currentInvitations.contains(invitation)
        case .cancelPair(let id): return pendingPair?.id == id
        case .unpair(let device): return currentDevices.contains(device)
        case .allow(let request), .deny(let request): return currentRequests.contains(request)
        case .revoke(let member):
            return isOwner && members.contains(member) && member.id != link.info.member
                && member.role != .owner && member.available(at:now)
        case .recover(let member):
            return isOwner && members.contains(member) && member.id != link.info.member
                && member.role == .member && member.active == 0 && member.expires == 0
        }
    }

    func refresh(silent: Bool = false) async {
        guard canManageDevices, !busy else { return }
        await run(silent:silent) { generation in
            try await reload(generation, includeAudit:!silent && auditOpen)
        }
    }

    func showAudit() async {
        guard isOwner, loaded, !busy else { return }
        hideCode()
        await run { generation in
            let page: AuditPage = try await link.api.call("audit")
            try await verifyAccount(generation)
            setAudit(page)
            auditOpen = true
        }
    }

    func loadOlderAudit() async {
        guard isOwner, loaded, auditOpen, !busy, let before = auditBefore else { return }
        await run { generation in
            let page: AuditPage = try await link.api.call("audit", ["before":before])
            try await verifyAccount(generation)
            guard auditOpen, auditBefore == before else { return }
            let older = page.events.sorted { $0.seq > $1.seq }
            guard older.allSatisfy({ $0.seq < before }),
                  Set(older.map(\.seq)).count == older.count,
                  page.next == nil || (page.next == older.last?.seq && (page.next ?? 0) > 0)
            else { throw ServiceConnection.Failure(code:400) }
            events.append(contentsOf:older)
            auditBefore = page.next
        }
    }

    private func setAudit(_ page: AuditPage) {
        events = page.events.sorted { $0.seq > $1.seq }
        auditBefore = page.next == events.last?.seq && (page.next ?? 0) > 0 ? page.next : nil
    }

    func closeAudit() {
        auditOpen = false
        events = []
        auditBefore = nil
    }

    func showGuestAccess(_ guest: Member) async {
        guard isOwner, loaded, !busy, guest.role == .guest, members.contains(guest) else { return }
        guestAccessID = guest.id
        guestAccess = nil
        await run { generation in
            try await reloadGuestAccess(guest.id, generation:generation)
        }
    }

    func closeGuestAccess() {
        guestAccessID = nil
        guestAccess = nil
    }

    private func reloadGuestAccess(_ id: String, generation: UUID) async throws {
        let access: GuestAccess?
        do {
            access = try await link.api.call("guest_access", ["id":id])
        } catch let failure as ServiceConnection.Failure where [404, 501].contains(failure.code) {
            access = nil
        }
        try await verifyAccount(generation)
        if guestAccessID == id { guestAccess = access }
    }

    func perform(_ action: Action) async {
        updateTime()
        guard !busy, canPerform(action) else { return }
        await run { generation in
            updateTime()
            guard canPerform(action) else { return }
            let api = link.api
            switch action {
            case .pair:
                let grant: Grant = try await api.call("pair", ["confirm":true])
                if grant.confirm == true && phoneRoute(grant) == nil {
                    // No phone could use this code, so take it back at once.
                    try await remove("unpair", id:grant.id, generation:generation)
                    hideCode(); pendingPair = nil
                    message = link.info.service == "team"
                        ? "手机还连不上这个服务。请退出并重新打开「Spark Team」，在询问是否允许手机连接时输入 y，再回来配对。"
                        : "手机连不上当前地址。请用服务的 HTTPS 地址重新连接，再回来配对。"
                } else {
                    try acceptGrant(grant, action:action, fallbackSeconds:300, generation:generation)
                }
            case .allow(let request), .deny(let request):
                let allow = action == .allow(request)
                do {
                    let _: Answer = try await api.call(allow ? "pair_allow" : "pair_deny", ["id":request.id])
                    message = allow ? "已允许，手机现在可以阅读。"
                        : "已拒绝，那台手机读不到任何资料。如果你的手机提示配对码已被使用，请重新生成。"
                } catch let failure as ServiceConnection.Failure where [404, 409].contains(failure.code) {
                    message = "这个请求已经过期或已有答复，请核对设备列表。"
                }
                try check(generation)
            case .invite(let role):
                try acceptGrant(await api.call("invite", ["role":role.rawValue]), action:action,
                                fallbackSeconds:86_400, generation:generation)
            case .recover(let member):
                try acceptGrant(await api.call("recover_member", member.managementPayload), action:action,
                                fallbackSeconds:300, generation:generation)
            case .withdraw(let invitation):
                let receipt: Receipt = try await api.call("withdraw", ["id":invitation.id])
                try check(generation)
                guard receipt.withdrawn == true else { throw ServiceConnection.Failure(code:400) }
                legacyInvitations.removeAll { $0.id == invitation.id }
                if issued?.id == invitation.id { hideCode() }
                message = invitation.recoveryMember == nil ? "已撤回邀请。" : "已撤回恢复邀请。"
            case .cancelPair(let id):
                try await remove("unpair", id:id, generation:generation)
                pendingPair = nil
                if issued?.id == id { hideCode() }
                message = "已撤销配对码。"
            case .unpair(let device):
                try await remove("unpair", id:device.id, generation:generation)
                message = "已解除所选设备的配对。"
            case .revoke(let member):
                let receipt: Receipt = try await api.call("revoke", member.managementPayload)
                try check(generation)
                guard receipt.revoked == true else { throw ServiceConnection.Failure(code:400) }
                message = member.role == .guest ? "已结束访客访问。" : "已移除成员，私人空间已保留。"
            }
            try await reload(generation, includeAudit:auditOpen)
        }
    }

    private func run(silent: Bool = false, _ operation: (UUID) async throws -> Void) async {
        busy = true
        if !silent { message = "" }
        let generation = generation
        defer { if self.generation == generation { busy = false } }
        do {
            try await verifyAccount(generation)
            try await operation(generation)
        } catch {
            guard self.generation == generation else { return }
            reset()
            guard !Task.isCancelled else { return }
            if let failure = error as? ServiceConnection.Failure {
                switch failure.code {
                case 401, 403:
                    legacyInvitations = []
                    message = "管理权限已失效，敏感状态已清除。请重新连接。"
                case 404, 409: message = "状态已变化或当前服务不支持此操作。请刷新后重新确认。"
                default: message = "服务未能确认结果，请刷新后查看当前状态。"
                }
            } else {
                message = "无法核实服务状态，请检查连接后刷新。"
            }
        }
    }

    private func verifyAccount(_ generation: UUID) async throws {
        let current = try await link.api.capabilities()
        try check(generation)
        let expected = link.info
        guard current.workspace == expected.workspace, current.service == expected.service,
              current.member == expected.member, current.role == expected.role, current.paired == expected.paired
        else { throw ServiceConnection.Failure(code:403) }
    }

    private func check(_ generation: UUID) throws {
        try Task.checkCancellation()
        guard generation == self.generation else { throw CancellationError() }
    }

    private func reload(_ generation: UUID, includeAudit: Bool) async throws {
        let api = link.api
        let devices: DevicePage = try await api.call("devices")
        var people = [Member]()
        var pending = [Invitation]()
        var hasList = false
        var audit: AuditPage?
        if isOwner {
            let members: ServiceConnection.ListPage<Member> = try await api.call("members")
            people = members.items
            do {
                let page: ServiceConnection.ListPage<Invitation> = try await api.call("invitations")
                pending = page.items.map { invitation in
                    guard invitation.recoveryMember == nil,
                          let target = legacyInvitations.first(where: { $0.id == invitation.id })?.recoveryMember
                    else { return invitation }
                    return Invitation(id:invitation.id, role:invitation.role, expires:invitation.expires,
                                      recoveryMember:target)
                }
                hasList = true
            } catch let failure as ServiceConnection.Failure where [404, 501].contains(failure.code) {
                pending = legacyInvitations
            }
            if includeAudit {
                audit = try await api.call("audit")
                try await verifyAccount(generation)
            }
            if let guestAccessID { try await reloadGuestAccess(guestAccessID, generation:generation) }
        }
        try check(generation)
        updateTime()
        self.devices = devices.items
        requests = (devices.requests ?? []).filter { $0.digits.wholeMatch(of: /[0-9]{4}/) != nil }
        // The first phone to answer uses the code up, so the picture goes away with it.
        if let pendingPair, requests.contains(where: { $0.id == pendingPair.id }) || self.devices.contains(where: { $0.id == pendingPair.id }) {
            if issued?.id == pendingPair.id { hideCode() }
            self.pendingPair = nil
        }
        self.members = people
        invitations = pending
        hasInvitationList = hasList
        if hasList {
            let pendingIDs = Set(pending.map(\.id))
            legacyInvitations.removeAll { !pendingIDs.contains($0.id) }
        }
        if hasList, let issued, !issued.pairing {
            if let invitation = currentInvitations.first(where: { $0.id == issued.id }) {
                self.issued?.expires = min(issued.expires, invitation.expires)
            } else {
                hideCode()
            }
        }
        if auditOpen, let audit { setAudit(audit) }
        loaded = true
    }

    private struct Answer: Decodable, Sendable { let state: String }

    /// Addresses a phone can use: those the service names, or the public address this Mac uses itself.
    private func phoneRoute(_ grant: Grant) -> ServiceRoute? {
        guard grant.confirm == true else { return nil }
        if let at = grant.at, let cert = grant.cert {
            return try? ServiceRoute(addresses:at.compactMap(URL.init(string:)), certificate:cert)
        }
        let endpoint = link.api.endpoint
        guard endpoint.host != "localhost", endpoint.host != "127.0.0.1" else { return nil }
        return try? ServiceRoute(addresses:[endpoint])
    }

    private func acceptGrant(_ grant: Grant, action: Action, fallbackSeconds: Int, generation: UUID) throws {
        try check(generation)
        let expires = grant.expires ?? (Int(now.timeIntervalSince1970) + fallbackSeconds)
        if action == .pair {
            guard let code = grant.pairing, !code.isEmpty else { throw ServiceConnection.Failure(code:400) }
            issued = Issued(id:grant.id, code:code, expires:expires, title:"设备配对码", pairing:true,
                            link:try phoneRoute(grant).flatMap { route in
                                try ServiceMode(rawValue:link.info.service).map {
                                    try PairingLink(service:$0, route:route, code:code)
                                }
                            })
            pendingPair = (grant.id, expires)
            return
        }
        guard let code = grant.invitation, !code.isEmpty else { throw ServiceConnection.Failure(code:400) }
        let invitation: Invitation
        if case .invite(let invitedRole) = action {
            invitation = Invitation(id:grant.id, role:invitedRole, expires:expires, recoveryMember:nil)
        } else if case .recover(let member) = action {
            invitation = Invitation(id:grant.id, role:.member, expires:expires, recoveryMember:member.id)
            legacyInvitations.removeAll { $0.recoveryMember == member.id }
        } else {
            throw ServiceConnection.Failure(code:400)
        }
        issued = Issued(id:grant.id, code:code, expires:expires, title:invitation.title, pairing:false)
        legacyInvitations.append(invitation)
    }

    private func remove(_ operation: String, id: String, generation: UUID) async throws {
        let receipt: Receipt = try await link.api.call(operation, ["id":id])
        try check(generation)
        guard receipt.revoked == true else { throw ServiceConnection.Failure(code:400) }
    }
}
