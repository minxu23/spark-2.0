import Foundation
import Testing
@testable import SparkMac

struct ServiceMembershipTests {
    @MainActor @Test func loadsOlderAuditOnlyWithServerCursor() async throws {
        let transport = Fixture(pagedAudit:true)
        let model = try model(using:transport)
        await model.refresh()
        await model.showAudit()
        #expect(model.events.map(\.seq) == [3, 2] && model.auditBefore == 2)
        await model.loadOlderAudit()
        #expect(model.events.map(\.seq) == [3, 2, 1] && model.auditBefore == nil)
        let calls = await transport.operations
        await model.loadOlderAudit()
        #expect(await transport.operations == calls)
        model.closeAudit()
        #expect(model.events.isEmpty && model.auditBefore == nil)
    }

    @MainActor @Test(arguments:[200, 404])
    func guestDetailsLoadActualGrantsAndClearWhenClosed(status: Int) async throws {
        let transport = Fixture(guestAccessStatus:status)
        let model = try model(using:transport)
        await model.refresh()
        let guest = try #require(model.members.first { $0.role == .guest })
        await model.showGuestAccess(guest)
        #expect(model.loaded)
        if status == 200 {
            let access = try #require(model.guestAccess)
            let grant = try #require(access.items.first)
            #expect(access.items.count == 1 && access.otherCount == 1)
            #expect(grant.title == "合成单项授权" && grant.expires == guest.expires)
        } else {
            #expect(model.guestAccess == nil)
        }
        model.closeGuestAccess()
        #expect(model.guestAccess == nil)
        await model.refresh(silent:true)
        let detailRequests = await transport.operations.filter { $0 == "guest_access" }
        #expect(detailRequests.count == 1)
        await model.showGuestAccess(guest)
        await transport.changeRole(to:"member")
        await model.refresh(silent:true)
        #expect(model.guestAccess == nil && !model.loaded)
    }

    @MainActor @Test func ownerUsesConfirmationTargetsAndClearsOnPermissionLoss() async throws {
        let transport = Fixture()
        let model = try model(using:transport)
        await model.refresh()
        #expect(model.loaded && model.isOwner && model.hasInvitationList)
        let member = try #require(model.members.first { $0.role == .member })
        let guest = try #require(model.members.first { $0.role == .guest })
        let device = try #require(model.currentDevices.first)
        #expect(model.canPerform(.revoke(guest)))
        model.updateTime(Date(timeIntervalSince1970:Double(guest.expires)))
        #expect(!model.canPerform(.revoke(guest)))
        #expect(!model.canPerform(.recover(guest)))

        #expect(await transport.mutations.isEmpty)
        await model.perform(.unpair(device))
        #expect(model.currentDevices.isEmpty)
        await model.perform(.unpair(device))
        await model.perform(.revoke(member))
        #expect(!model.canPerform(.revoke(member)))
        let removed = try #require(model.members.first { $0.id == member.id })
        await model.perform(.recover(removed))
        #expect(model.issued?.title == "成员恢复邀请")
        let invitation = try #require(model.currentInvitations.first)
        #expect(invitation.recoveryMember == removed.id && invitation.title == "成员恢复邀请")
        model.hideCode()
        #expect(model.issued == nil && model.canPerform(.withdraw(invitation)))
        await model.perform(.withdraw(invitation))
        #expect(model.currentInvitations.isEmpty)
        #expect(await transport.mutations == ["unpair", "revoke", "recover_member", "withdraw"])

        await model.showAudit()
        #expect(model.auditOpen && model.events.map(\.seq) == [2, 1])
        #expect(model.auditBefore == nil)
        #expect(model.events.first?.resultLabel == "拒绝")
        #expect(model.events.last?.resultLabel == "未记录（旧版）")
        #expect(model.events.last?.targetLabel == "—")
        await transport.changeRole(to:"member")
        await model.refresh(silent:true)
        #expect(!model.loaded && !model.auditOpen && model.events.isEmpty)
        #expect(model.members.isEmpty && model.devices.isEmpty && model.currentInvitations.isEmpty)
        #expect(model.issued == nil && !model.canPerform(.recover(removed)))
    }

    @MainActor @Test(arguments:[404, 501])
    func usesLegacyWithdrawHandleAfterHidingInvitation(unsupportedStatus: Int) async throws {
        let transport = Fixture(invitationListStatus:unsupportedStatus, solo:true)
        let model = try model(using:transport)
        await model.refresh()
        #expect(model.loaded && !model.hasInvitationList)
        await model.perform(.invite(.guest))
        let invitation = try #require(model.currentInvitations.first)
        #expect(model.isSolo && invitation.recoveryMember == nil && invitation.title == "访客邀请")
        model.hideCode()
        await model.refresh()
        #expect(model.currentInvitations.count == 1)
        #expect(!model.canPerform(.invite(.owner)))
        await model.perform(.withdraw(invitation))
        #expect(model.currentInvitations.isEmpty)
        #expect(await transport.mutations == ["invite", "withdraw"])
    }

    @MainActor @Test(arguments:[200, 404])
    func retainsLocallyIssuedRecoveryTargetOnOlderServices(status: Int) async throws {
        let transport = Fixture(invitationListStatus:status, includesRecoveryTarget:false, removed:true, solo:true)
        let model = try model(using:transport)
        await model.refresh()
        let removed = try #require(model.members.first { $0.role == .member })
        #expect(model.isSolo && model.canPerform(.invite(.member)) && model.canPerform(.recover(removed)))
        await model.perform(.recover(removed))
        let first = try #require(model.currentInvitations.first)
        #expect(first.recoveryMember == removed.id)
        await model.showAudit()
        #expect(model.issued == nil)
        model.closeAudit()
        await model.refresh()
        #expect(model.currentInvitations.first?.recoveryMember == removed.id)
        let expiry = try #require(model.currentInvitations.first?.expires)
        model.updateTime(Date(timeIntervalSince1970:Double(expiry)))
        #expect(model.currentInvitations.isEmpty && !model.canPerform(.withdraw(first)))
    }

    @MainActor @Test func decodesServerInvitationsWithoutLocallyIssuedCodes() async throws {
        let transport = Fixture(removed:true, solo:true, existingRecovery:true)
        let model = try model(using:transport)
        await model.refresh()
        #expect(model.isSolo && model.issued == nil)
        let recovery = try #require(model.currentInvitations.first { $0.id == "ticket" })
        #expect(recovery.recoveryMember == "member" && recovery.title == "成员恢复邀请")
        let ordinary = model.currentInvitations.filter { $0.id != recovery.id }
        #expect(ordinary.count == 2)
        #expect(ordinary.allSatisfy { $0.recoveryMember == nil && $0.title == "团队成员邀请" })
        await model.perform(.withdraw(recovery))
        #expect(model.currentInvitations.count == 2 && model.message == "已撤回恢复邀请。")
    }

    @MainActor @Test func permissionLossClearsOutstandingCredentialAndWithdrawalTarget() async throws {
        let transport = Fixture(invitationListStatus:404, solo:true)
        let model = try model(using:transport)
        await model.refresh()
        await model.perform(.invite(.guest))
        let invitation = try #require(model.currentInvitations.first)
        #expect(model.issued != nil)
        await transport.changeRole(to:"member")
        await model.refresh(silent:true)
        #expect(model.issued == nil && !model.loaded && !model.canPerform(.withdraw(invitation)))
        await transport.changeRole(to:"owner")
        await model.refresh()
        #expect(model.loaded && model.currentInvitations.isEmpty)
        #expect(await transport.mutations == ["invite"])
    }

    @MainActor @Test(arguments:[("member", false), ("member", true), ("owner", true), ("guest", false)])
    func ordinaryAndRestrictedAccounts(role: String, paired: Bool) async throws {
        let transport = Fixture(role:role, paired:paired)
        let model = try model(using:transport, role:role, paired:paired)
        await model.refresh()
        await model.showAudit()
        await model.perform(.invite(.guest))
        #expect(!model.isOwner && model.members.isEmpty && model.events.isEmpty)
        #expect(await transport.operations == (role == "member" && !paired ? ["capabilities", "devices"] : []))
    }

    @MainActor private func model(using fixture: Fixture, role: String = "owner", paired: Bool = false) throws -> ServiceMembership {
        let api = try ServiceConnection(address:"http://127.0.0.1", token:String(repeating:"a",count:43)) {
            try await fixture.respond($0)
        }
        return ServiceMembership(link:.init(api:api, info:.init(version:1, workspace:"synthetic",
                      service:"team", member:"owner", role:role, paired:paired, episode:false, remaining:0)))
    }

    private actor Fixture {
        let invitationListStatus: Int
        let guestAccessStatus: Int
        let pagedAudit: Bool
        let includesRecoveryTarget, paired, solo, existingRecovery: Bool
        var role: String
        var removed: Bool
        var device = true
        var pendingRole: String?
        let guestExpiry = Int(Date().timeIntervalSince1970) + 600
        private(set) var operations = [String]()
        private(set) var mutations = [String]()

        init(invitationListStatus: Int = 200, includesRecoveryTarget: Bool = true, role: String = "owner",
             paired: Bool = false, removed: Bool = false, solo: Bool = false, existingRecovery: Bool = false,
             pagedAudit: Bool = false, guestAccessStatus: Int = 200) {
            self.invitationListStatus = invitationListStatus
            self.includesRecoveryTarget = includesRecoveryTarget
            self.pagedAudit = pagedAudit
            self.guestAccessStatus = guestAccessStatus
            self.role = role; self.paired = paired
            self.removed = removed; self.solo = solo; self.existingRecovery = existingRecovery
            pendingRole = existingRecovery ? "member" : nil
        }

        func changeRole(to role: String) { self.role = role }

        func respond(_ request: URLRequest) throws -> (Data, URLResponse) {
            let url = try #require(request.url)
            let op = url.lastPathComponent
            operations.append(op)
            let body = try #require(request.httpBody)
            let json = try #require(JSONSerialization.jsonObject(with:body) as? [String:Any])
            let input = json.compactMapValues { $0 as? String }
            var response: [String:Any]
            var status = 200
            switch op {
            case "capabilities":
                response = ["version":1, "workspace":"synthetic", "service":"team", "member":"owner", "role":role,
                            "paired":paired, "episode":false, "remaining":0]
            case "devices":
                let rows = device ? [["id":"device", "label":"合成设备"]] : []
                response = ["items":rows]
            case "members":
                var rows: [[String:Any]] = [["id":"owner", "role":"owner", "active":1, "expires":0]]
                if !solo || removed {
                    rows.append(["id":"member", "role":"member", "active":removed ? 0 : 1, "expires":0])
                }
                if !solo { rows.append(["id":"guest", "role":"guest", "active":1, "expires":guestExpiry]) }
                response = ["items":rows]
            case "invitations":
                status = invitationListStatus
                var rows: [[String:Any]] = []
                if let pendingRole {
                    var row: [String:Any] = ["id":"ticket", "role":pendingRole, "expires":guestExpiry]
                    if pendingRole == "member" && includesRecoveryTarget { row["recovery_member"] = "member" }
                    rows.append(row)
                }
                if existingRecovery {
                    rows.append(["id":"ordinary-missing", "role":"member", "expires":guestExpiry])
                    rows.append(["id":"ordinary-null", "role":"member", "expires":guestExpiry, "recovery_member":NSNull()])
                }
                response = ["items":rows]
            case "unpair":
                #expect(input == ["id":"device"])
                mutations.append(op)
                device = false
                response = ["revoked":true]
            case "revoke":
                #expect(input == ["id":"member"])
                mutations.append(op)
                removed = true
                response = ["revoked":true]
            case "invite", "recover_member":
                #expect(input == (op == "invite" ? ["role":"guest"] : ["id":"member"]))
                mutations.append(op)
                pendingRole = op == "invite" ? "guest" : "member"
                response = ["id":"ticket", "invitation":String(repeating:"c",count:43)]
            case "withdraw":
                #expect(input == ["id":"ticket"])
                mutations.append(op)
                pendingRole = nil
                response = ["withdrawn":true]
            case "audit":
                if let before = json["before"] as? Int {
                    #expect(pagedAudit && before == 2 && json.count == 1)
                    response = ["events":[["seq":1, "actor":"owner", "action":"invite", "target":"", "at":1]],
                                "next":NSNull()]
                } else {
                    #expect(json.isEmpty)
                    let first = pagedAudit ? 2 : 1
                    response = ["events":[
                        ["seq":first, "actor":"owner", "action":"withdraw", "target":String(repeating:"f",count:64), "at":2],
                        ["seq":first + 1, "actor":"owner", "action":"recover_join", "target":"", "at":3, "result":"denied"]
                    ]]
                    if pagedAudit { response["next"] = first }
                }
            case "guest_access":
                #expect(input == ["id":"guest"])
                status = guestAccessStatus
                response = ["items":[["id":"synthetic-doc", "title":"合成单项授权", "expires":guestExpiry]],
                            "other_count":1]
            default:
                Issue.record("Unexpected membership operation")
                status = 500
                response = [:]
            }
            let http = try #require(HTTPURLResponse(url:url, statusCode:status, httpVersion:nil, headerFields:nil))
            return (try JSONSerialization.data(withJSONObject:response), http)
        }
    }
}
