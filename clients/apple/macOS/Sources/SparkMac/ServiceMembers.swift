import SwiftUI

struct ServiceMembers: View {
    let link: ServiceLink
    struct Member: Decodable,Identifiable {
        let id, role: String
        let active, expires: Int
    }
    struct Device: Decodable,Identifiable { let id,label: String }
    struct Grant: Decodable { let id: String; let pairing,invitation: String? }
    struct Ack: Decodable { let revoked,withdrawn: Bool? }
    @State private var people = [Member]()
    @State private var devices = [Device]()
    @State private var grant: Grant?
    @State private var error = ""
    @State private var busy = false
    @State private var revoke: String?
    @State private var target = ""

    private var owner: Bool { link.info.role == "owner" }
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            if link.info.paired || link.info.role == "guest" {
                Text("请使用主凭据管理设备和成员。").foregroundStyle(.secondary)
            } else {
                HStack {
                    Button("配对设备") { create("pair") }
                    if owner {
                        Button("邀请成员") { create("invite","member") }
                        Button("邀请访客") { create("invite","guest") }
                    }
                    Spacer()
                    Button("刷新") { run {} }
                }.disabled(grant != nil)
                if let grant {
                    Text(grant.pairing != nil ? "五分钟有效，限一次使用。":"一天有效，限一次使用。访客权限同时到期。")
                    Text(verbatim:grant.pairing ?? grant.invitation ?? "").font(.system(.body,design:.monospaced)).textSelection(.enabled)
                    HStack {
                        Button("隐藏") { self.grant = nil }
                        Button("撤回") { run {
                            let _:Ack = try await link.api.call(grant.pairing != nil ? "unpair":"withdraw",["id":grant.id])
                            self.grant = nil
                        } }
                    }
                }
                ScrollView {
                    VStack(alignment:.leading,spacing:10) {
                        Text("我的已配对设备").font(.headline)
                        ForEach(devices) { device in
                            HStack {
                                Text(verbatim:device.label)
                                Spacer()
                                Button("解除配对") { target = device.id; revoke = "unpair" }
                            }
                        }
                        if owner {
                            Text("成员").font(.headline)
                            ForEach(people) { person in
                                HStack {
                                    Text(person.role=="guest" ? "访客" : person.role=="owner" ? "所有者":"成员")
                                    Text(verbatim:person.id).textSelection(.enabled)
                                    Spacer()
                                    if person.active == 0 || (person.expires > 0 && Double(person.expires) <= Date().timeIntervalSince1970) {
                                        Text("已失效").foregroundStyle(.secondary)
                                    } else if person.id != link.info.member {
                                        Button("移除") { target = person.id; revoke = "revoke" }
                                    }
                                }
                            }
                        }
                    }.frame(maxWidth:.infinity,alignment:.leading)
                }
                Text(error).foregroundStyle(.secondary)
            }
        }.disabled(busy)
        .task { if !link.info.paired && link.info.role != "guest" {run {}} }
        .alert("确认撤销访问？", isPresented:Binding(get:{revoke != nil},set:{if !$0 {revoke=nil}}),presenting:revoke) { op in
            Button("撤销",role:.destructive) { run {
                let _:Ack = try await link.api.call(op,["id":target])
            } }
            Button("取消",role:.cancel) {}
        } message:{ _ in Text("目标 " + target + "。已有的外部副本无法收回。") }
    }

    private func create(_ op:String,_ role:String = "") {
        run { grant = try await link.api.call(op,role.isEmpty ? [:]:["role":role]) }
    }

    private func run(_ action:@escaping @MainActor () async throws -> Void) {
        guard !busy else {return}
        busy = true; error = ""
        Task { @MainActor in
            defer { busy = false }
            do {
                try await action()
                let list:ServiceConnection.ListPage<Device> = try await link.api.call("devices")
                devices = list.items
                if owner {
                    let users:ServiceConnection.ListPage<Member> = try await link.api.call("members")
                    people = users.items
                }
            } catch {
                people = []; devices = []; grant = nil
                self.error = error.localizedDescription
            }
        }
    }
}
