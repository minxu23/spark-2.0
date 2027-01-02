import Testing
import AppKit
import Foundation
@testable import SparkMac

struct ServiceConnectionTests {
    @MainActor @Test(.enabled(if:ProcessInfo.processInfo.environment["SPARK_SNAPSHOT_DIR"] != nil))
    func serviceWindows() async throws {
        _ = NSApplication.shared
        let directory = URL(fileURLWithPath:try #require(ProcessInfo.processInfo.environment["SPARK_SNAPSHOT_DIR"]))
        let library = try await LocalLibrary.load(LocalLibrary.scan(LibraryLocation(WorkflowTests().root())))
        let workspace = Workspace(local:library)
        for tab in ["连接","统一搜索","远端任务","成员与设备"] {
            let panel = ServicePanel(workspace:workspace,initialTab:tab)
            try await ShelfTests().capture(panel,CGSize(width:680,height:504),directory,"服务"+tab)
        }
    }

    @Test func rejectPlainRemote() {
        for address in ["http://example.org","https://user:pass@example.org","https://example.org?q=bad","file:///tmp/"] {
            #expect(throws:ServiceConnection.Failure.self) {
                _ = try ServiceConnection(address:address, token:String(repeating:"a",count:43))
            }
        }
    }

    @MainActor @Test func namedCopiesStayUniqueWhenLocalFileIsRenamed() async throws {
        let api = try ServiceConnection(address:"https://fixture.invalid",token:String(repeating:"a",count:32)) { _ in
            throw URLError(.notConnectedToInternet)
        }
        let info = ServiceConnection.Info(version:1,workspace:"fixture",service:"team",member:"owner",role:"owner",
                                          paired:false,episode:false,remaining:0)
        let location = try LibraryLocation(WorkflowTests().root())
        let library = try await LocalLibrary.load(LocalLibrary.scan(location))
        let link = ServiceLink(api:api,info:info)
        let sync = ServiceSync(link:link,library:library,book:SyncReceipts(nil))
        let title = "../临床/笔记\n" + String(repeating:"长标题📚",count:60)
        func doc(_ id: String, title: String, rev: Int) -> ServiceConnection.Document {
            .init(id:id,owner:info.member,title:title,rev:rev,body:"合成正文",archived:false)
        }
        let first = doc("first",title:title,rev:1)
        let saved = try sync.accept(first)
        let original = location.folder.appendingPathComponent(saved.path)
        let originalName = original.lastPathComponent
        #expect(saved.path.hasPrefix(library.prefix + "笔记/服务同步/临床 笔记"))
        #expect(originalName.utf8.count <= 255)
        #expect(originalName.hasSuffix(".md"))
        let sameTitle = try sync.accept(doc("second",title:title,rev:1))
        #expect(sameTitle.path != saved.path)
        let unnamed = try sync.accept(doc("third",title:"../:*?<>",rev:1))
        #expect((unnamed.path as NSString).lastPathComponent.hasPrefix("未命名（服务副本）"))

        let originalText = try LibraryWriter.latest(location,path:saved.path)
        let edited = originalText + "\n本地编辑"
        try LibraryWriter.write(location,path:saved.path,text:edited,expected:originalText)
        let parent = original.deletingLastPathComponent()
        let moved = parent.appendingPathComponent("用户改名.md")
        try FileManager.default.moveItem(at:original,to:moved)
        let reopenedLibrary = try await LocalLibrary.load(LocalLibrary.scan(location))
        let reopened = ServiceSync(link:link,library:reopenedLibrary,book:SyncReceipts(nil))
        #expect(throws:LibraryWriter.Conflict.self) { try reopened.accept(first) }
        #expect(throws:LibraryWriter.Conflict.self) { try reopened.accept(doc("first",title:"远端新标题",rev:2)) }
        #expect(try String(contentsOf:moved,encoding:.utf8) == edited)
        let names = try FileManager.default.contentsOfDirectory(atPath:parent.path).filter { $0.hasSuffix(".md") }
        #expect(Set(names) == Set(["用户改名.md",(sameTitle.path as NSString).lastPathComponent,
                                  (unnamed.path as NSString).lastPathComponent]))
    }

    @MainActor @Test func aSummaryOfTheServiceIsSavedAsOneAndIsNoNews() async throws {
        let api = try ServiceConnection(address:"https://fixture.invalid",token:String(repeating:"a",count:32)) { _ in
            throw URLError(.notConnectedToInternet)
        }
        let info = ServiceConnection.Info(version:1,workspace:"fixture",service:"team",member:"owner",role:"owner",
                                          paired:false,episode:false,remaining:0)
        let root = try LibraryLocation(WorkflowTests().root())
        let library = try await LocalLibrary.load(LocalLibrary.scan(root))
        let sync = ServiceSync(link:.init(api:api,info:info),library:library,book:SyncReceipts(nil))
        var paths: [String] = []
        for (id, kind, category, source) in [("s","show","播客","示例节目"), ("m","meeting","会议","示例大会"), ("t","topic","播客","示例节目: 第\\\"二\\\"季 #1")] {
            let wire = #"{"id":"\#(id)","owner":"owner","title":"标题\#(id)","rev":1,"body":"合成正文","archived":false,"digest":{"kind":"\#(kind)","category":"\#(category)","source":"\#(source)"}}"#
            let doc = try JSONDecoder().decode(ServiceConnection.Document.self, from: Data(wire.utf8))
            paths.append(try sync.accept(doc).path)
        }
        #expect(paths.map { ($0 as NSString).deletingLastPathComponent } ==
                ["播客/示例节目", "会议/示例大会", "笔记/服务同步"].map { library.prefix + $0 })
        let loaded = try await LocalLibrary.load(LocalLibrary.scan(root))
        let saved = paths.compactMap { path in loaded.articles.first { $0.documents.first?.path == path } }
        #expect(saved.count == 3 && saved.allSatisfy(\.isAbout))
        #expect(saved.map(\.isShowSummary) == [true, false, false] && saved[1].isMeetingSummary && saved[2].isRoundup)
        #expect(saved.map(\.source) == ["示例节目", "示例大会", "示例节目: 第\"二\"季 #1"])
        // A later text of the same page takes the place of the one before it.
        let second = ServiceConnection.Document(id:"s",owner:info.member,title:"标题s",rev:2,body:"新的正文",archived:false,
                                                digest:.init(kind:"show",category:"播客",source:"示例节目"))
        #expect(try sync.accept(second).path == paths[0])
        let folder = root.folder.appending(path:(paths[0] as NSString).deletingLastPathComponent)
        #expect(try FileManager.default.contentsOfDirectory(atPath:folder.path).filter { $0.hasSuffix(".md") }.count == 1)
    }

    // A programme keeps one summary: the copy that the service replaced goes once the new one is here, and only then.
    @MainActor @Test(arguments: ["replaced", "kept by the service", "edited", "held", "no answer"])
    func anOlderDownloadedSummaryLeavesWhenTheServiceHasReplacedIt(_ state: String) async throws {
        @Sendable func wire(_ id: String, archived: Bool = false) -> String {
            #"{"id":"\#(id)","owner":"owner","title":"示例节目","rev":1,"body":"合成正文\#(id)","archived":\#(archived),"digest":{"kind":"show","category":"播客","source":"示例节目"}}"#
        }
        let api = try ServiceConnection(address:"https://fixture.invalid",token:String(repeating:"a",count:32)) { request in
            if state == "no answer" { throw URLError(.timedOut) }
            return (Data(wire("old", archived: state != "kept by the service").utf8),
                    HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let info = ServiceConnection.Info(version:1,workspace:"fixture",service:"team",member:"owner",role:"owner",
                                          paired:false,episode:false,remaining:0)
        let root = try LibraryLocation(WorkflowTests().root())
        let book = SyncReceipts(nil)
        func sync() async throws -> ServiceSync {
            ServiceSync(link:.init(api:api,info:info),library:try await LocalLibrary.load(LocalLibrary.scan(root)),book:book)
        }
        func doc(_ id: String) throws -> ServiceConnection.Document {
            try JSONDecoder().decode(ServiceConnection.Document.self, from: Data(wire(id).utf8))
        }
        let first = try await sync().accept(doc("old"))
        if state == "edited" {
            let file = root.folder.appending(path: first.path)
            try Data((String(contentsOf: file, encoding: .utf8) + "\n我加的一句\n").utf8).write(to: file)
        }
        let next = try await sync()
        let plan = try next.previewDownload(doc("new"))
        let saved = try next.accept(doc("new"))
        var gone: [String] = []
        let result = try await next.retireOlderSummaries(than: saved, of: plan, holds: { _, _, _, _ in state == "held" ? "有划线或批注" : nil },
                                                         discard: { url in gone.append(url.lastPathComponent); try FileManager.default.removeItem(at: url) })
        let folder = root.folder.appending(path: (saved.path as NSString).deletingLastPathComponent)
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".md") }
        if state == "replaced" {
            #expect(gone == [(first.path as NSString).lastPathComponent] && result.kept.isEmpty)
            // One file, under the name of the programme alone, and a later text of it still finds it.
            #expect(names == ["示例节目（服务副本）.md"] && (result.path as NSString).lastPathComponent == names[0])
            let later = ServiceConnection.Document(id:"new",owner:"owner",title:"示例节目",rev:2,body:"更新的正文",archived:false,
                                                   digest:.init(kind:"show",category:"播客",source:"示例节目"))
            #expect(try await sync().accept(later).path == result.path)
        } else {
            #expect(gone.isEmpty && names.count == 2 && result.kept.count == 1 && result.path == saved.path)
        }
    }

    // What the person has put into a downloaded copy keeps it, as the real rules of the programme page see it.
    // A copy that cannot be moved stays too, and another programme or a meeting in the same folder is left alone.
    @MainActor @Test(arguments: ["highlight", "star", "later", "cannot move", "another programme", "meeting"])
    func whatIsNotTheSameSummaryOrWasMarkedStays(_ state: String) async throws {
        let meeting = state == "meeting", strange = state == "another programme"
        @Sendable func wire(_ id: String, archived: Bool = false) -> String {
            // Names that cannot be folders: both programmes' copies go to the one shared folder.
            let source = strange ? (id == "old" ? "甲/节目" : "乙/节目") : "示例节目"
            return #"{"id":"\#(id)","owner":"owner","title":"示例","rev":1,"body":"一段合成正文\#(id)","archived":\#(archived),"digest":{"kind":"\#(meeting ? "meeting" : "show")","category":"播客","source":"\#(source)"}}"#
        }
        let api = try ServiceConnection(address:"https://fixture.invalid",token:String(repeating:"a",count:32)) { request in
            (Data(wire("old", archived: true).utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let info = ServiceConnection.Info(version:1,workspace:"fixture",service:"team",member:"owner",role:"owner",
                                          paired:false,episode:false,remaining:0)
        let root = try LibraryLocation(WorkflowTests().root())
        let book = SyncReceipts(nil)
        let suite = try #require(UserDefaults(suiteName: testSuite("retire." + UUID().uuidString)))
        func sync() async throws -> ServiceSync {
            ServiceSync(link:.init(api:api,info:info),library:try await LocalLibrary.load(LocalLibrary.scan(root)),book:book)
        }
        func doc(_ id: String) throws -> ServiceConnection.Document {
            try JSONDecoder().decode(ServiceConnection.Document.self, from: Data(wire(id).utf8))
        }
        let first = try await sync().accept(doc("old"))
        let library = try await LocalLibrary.load(LocalLibrary.scan(root))
        let workspace = Workspace(local: library, defaults: suite)
        let jobs = try #require(workspace.jobs)
        let page = try #require(library.articles.first { $0.documents.contains { $0.path == first.path } })
        if state == "highlight" {
            try workspace.journal?.save(LocalMark(id: "m1", block: 0, start: 0, quote: "一段合成正文", comment: "", total: 6, before: "", after: ""),
                                        path: first.path)
        }
        if state == "star" { workspace.toggleFlag(page, star: true) }
        if state == "later" { workspace.toggleFlag(page, star: false) }
        let next = try await sync()
        let plan = try next.previewDownload(doc("new"))
        let saved = try next.accept(doc("new"))
        var moved = 0
        let result = try await next.retireOlderSummaries(than: saved, of: plan, holds: { page, path, text, fresh in
            jobs.holds(page, path: path, text: text, workspace: workspace, library: fresh)
        }, discard: { _ in
            moved += 1
            if state == "cannot move" { throw CocoaError(.fileWriteNoPermission) }
        })
        #expect(FileManager.default.fileExists(atPath: root.folder.appending(path: first.path).path))
        #expect(FileManager.default.fileExists(atPath: root.folder.appending(path: result.path).path))
        #expect(moved == (state == "cannot move" ? 1 : 0))
        #expect(result.kept.count == (meeting || strange ? 0 : 1))
        // The one that the service put away cannot be downloaded again.
        #expect(throws: ServiceConnection.Failure.self) {
            _ = try next.previewDownload(JSONDecoder().decode(ServiceConnection.Document.self, from: Data(wire("old", archived: true).utf8)))
        }
    }

    @MainActor @Test func existingFilesCannotClaimOrOverwriteNamedCopy() async throws {
        let address = "https://fixture.invalid"
        let api = try ServiceConnection(address:address,token:String(repeating:"a",count:32)) { _ in
            throw URLError(.notConnectedToInternet)
        }
        let info = ServiceConnection.Info(version:1,workspace:"fixture",service:"team",member:"owner",role:"owner",
                                          paired:false,episode:false,remaining:0)
        let root = try LibraryLocation(WorkflowTests().root())
        let library = try await LocalLibrary.load(LocalLibrary.scan(root))
        let sync = ServiceSync(link:.init(api:api,info:info),library:library,book:SyncReceipts(nil))
        func digest(_ parts: [String]) -> String {
            LibraryWriter.hash(parts.map { "\($0.utf8.count):\($0)" }.joined())
        }
        func doc(_ id: String, revision: Int = 1) -> ServiceConnection.Document {
            .init(id:id,owner:info.member,title:"同名",rev:revision,body:"合成正文",archived:false)
        }
        let account = digest([root.storageID,address,info.workspace,info.member])
        let prefix = library.prefix + "笔记/服务同步/"
        let occupied = prefix + "同名（服务副本）.md"
        try LibraryWriter.write(root,path:occupied,text:"已有本机笔记")
        #expect(try sync.accept(doc("occupied")).path.hasPrefix(prefix + "同名（服务副本）（"))
        #expect(try LibraryWriter.latest(root,path:occupied) == "已有本机笔记")

        let oldAccount = digest([root.storageID,info.workspace,info.member])
        let unscoped = prefix + digest([oldAccount,"known"]) + ".md"
        try LibraryWriter.write(root,path:unscoped,text:"早期同步副本")
        let saved = try sync.accept(doc("known"))
        #expect(saved.path != unscoped)
        #expect(try LibraryWriter.latest(root,path:unscoped) == "早期同步副本")
        let legacy = prefix + digest([account,"known"]) + ".md"
        try LibraryWriter.write(root,path:legacy,text:"后来出现的同路径文件")
        #expect(try sync.accept(doc("known",revision:2)).path == saved.path)
        #expect(try LibraryWriter.latest(root,path:legacy) == "后来出现的同路径文件")
    }

    @Test(.enabled(if:ProcessInfo.processInfo.environment["SPARK_TEST_SERVICES"] != nil))
    @MainActor func liveServices() async throws {
        let root = try #require(ProcessInfo.processInfo.environment["SPARK_TEST_SERVICES"])
        var spaces = Set<String>()
        for mode in ["team","cloud"] {
            let dir = URL(fileURLWithPath:root).appendingPathComponent(mode)
            let address = try String(contentsOf:dir.appendingPathComponent("address"),encoding:.utf8)
            try #require(URLComponents(string:address)?.host == "127.0.0.1")
            let secret = try String(contentsOf:dir.appendingPathComponent("owner.token"),encoding:.utf8)
            let api = try ServiceConnection(address:address,token:secret)
            let info = try await api.capabilities()
            #expect(info.service == mode)
            #expect(spaces.insert(info.workspace).inserted)
            let rev = try await api.save(id:"doc",base:0,title:"测试",body:"正文"+mode,request:"request")
            #expect(rev.rev == 1)
            let items = try await api.search("正文")
            #expect(items.count == 1)
            let current = try await api.read("doc")
            #expect(current.body == "正文"+mode)
            let versions = try await api.visibleVersions(["doc","gone"])
            #expect(versions == ["doc":1])
            let rootURL = try WorkflowTests().root()
            let loc = try LibraryLocation(rootURL)
            let library = try await LocalLibrary.load(LocalLibrary.scan(loc))
            let link = ServiceLink(api:api,info:info)
            let sync = ServiceSync(link:link,library:library,book:SyncReceipts(nil))
            let path = try sync.accept(current).path
            #expect(try sync.accept(current).path == path)
            _ = try await api.save(id:"doc",base:1,title:"新标题",body:"正文"+mode,request:"rename")
            let renamed = try await api.read("doc")
            #expect(try sync.accept(renamed).path == path)
            let old = try LibraryWriter.latest(loc,path:path)
            #expect(old.contains("新标题"))
            try LibraryWriter.write(loc,path:path,text:old+"Edited",expected:old)
            #expect(throws:LibraryWriter.Conflict.self) { try sync.accept(current) }
            let article = Article(id:"original",kind:"信息",source:"a",title:"Title",summary:"",sections:["text"])
            let sent = try await sync.send(article)
            let replay = try await sync.send(article)
            #expect(sent.id == replay.id && sent.rev == replay.rev)
            #expect(try await api.search("Title").count == 1)
            var edited = article
            edited.sections = ["v2"]
            let sentAgain = try await sync.send(edited)
            #expect(sentAgain.rev == 2 && sentAgain.id == sent.id)
            _ = try await api.save(id:sent.id,base:2,title:"other",body:"external",request:"external")
            edited.sections = ["conflict"]
            await #expect(throws:ServiceConnection.Failure.self) { _ = try await sync.send(edited) }
            let request = link.episodeRequest(video:"abcdefghijk",audio:false)
            #expect(request != link.episodeRequest(video:"abcdefghijk",audio:true))
            #expect(request != link.episodeRequest(video:"abcdefghijl",audio:false))
            #expect(request != link.episodeRequest(video:"abcdefghijk",audio:false,model:"some/model"))
            await #expect(throws:ServiceConnection.Failure.self) {
                _ = try await api.save(id:"doc",base:0,title:"old",body:"conflict",request:"other")
            }
            struct Pair:Decodable {let id,pairing:String}
            let pair:Pair = try await api.call("pair")
            let code = try ServiceConnection(address:address,token:pair.pairing)
            struct Device:Decodable {let id,token:String}
            let device:Device = try await code.call("redeem",["label":"Mac"])
            let peer = try ServiceConnection(address:address,token:device.token)
            try await verifyPairedReview(owner:api, address:address, device:device.token)
            let listed = try await peer.search("正文")
            #expect(listed.count == 1)
            struct Revoked:Decodable {let revoked:Bool}
            let _:Revoked = try await api.call("unpair",["id":device.id])
            await #expect(throws:ServiceConnection.Failure.self) { _ = try await peer.read("doc") }
            try await membershipRoundTrip(link, address:address)
            let preview:ServiceConnection.Preview = try await api.call("preview",["video":"abcdefghijk"])
            #expect(!preview.allowAudio && !preview.paidModel)
            let job:ServiceConnection.Job = try await api.call("submit",["request":"key","video":preview.video])
            var final = job
            for _ in 0..<60 {
                final = try await api.call("status",["id":job.id])
                if final.state=="done" {break}
                try await Task.sleep(for:.milliseconds(50))
            }
            #expect(final.summary=="样例摘要")
            let updated = try await sync.importEpisode(final,title:"测试节目",kind:"播客")
            #expect(EpisodeIndex(updated).videos["abcdefghijk"] != nil)
            await #expect(throws:LibraryWriter.Failure.self) {
                _ = try await sync.importEpisode(final,title:"重复",kind:"播客")
            }
            let rows:ServiceConnection.ListPage<ServiceConnection.Job> = try await api.call("jobs")
            #expect(rows.items.count==1)
            try await attachmentRoundTrip(sync)
        }
    }

    @MainActor private func membershipRoundTrip(_ owner: ServiceLink, address: String) async throws {
        typealias Membership = ServiceMembership
        struct Joined: Decodable, Sendable { let id, token: String }
        struct Paired: Decodable, Sendable { let id, token: String }
        struct Rotation: Decodable, Sendable { let rotated: Bool }

        let api = owner.api
        let started = Int(Date().timeIntervalSince1970)
        let baseline: Membership.AuditPage = try await api.call("audit")
        let lastSequence = baseline.events.first?.seq ?? 0
        var credentials = [String]()

        func access(_ credential: String) throws -> ServiceConnection {
            try ServiceConnection(address:address, token:credential)
        }

        func invite(_ role: String, seconds: Int = 86_400) async throws -> (String, ServiceConnection) {
            let grant: Membership.Grant = try await api.call("invite", ["role":role, "seconds":seconds])
            guard let code = grant.invitation else { throw ServiceConnection.Failure(code:400) }
            credentials.append(code)
            return (grant.id, try access(code))
        }

        func pair(_ account: ServiceConnection, label: String) async throws -> (String, ServiceConnection) {
            let grant: Membership.Grant = try await account.call("pair")
            guard let code = grant.pairing else { throw ServiceConnection.Failure(code:400) }
            credentials.append(code)
            let device: Paired = try await access(code).call("redeem", ["label":label])
            credentials.append(device.token)
            return (device.id, try access(device.token))
        }

        func requireDenied(_ operation: () async throws -> Void) async throws {
            do {
                try await operation()
                Issue.record("Expected HTTP 403")
            } catch let failure as ServiceConnection.Failure {
                #expect(failure.code == 403)
            }
        }

        let (memberInvite, invitee) = try await invite("member")
        let (withdrawnInvite, withdrawn) = try await invite("guest")
        let pending: ServiceConnection.ListPage<Membership.Invitation> = try await api.call("invitations")
        #expect(pending.items.contains {
            $0.id == memberInvite && $0.role == .member && $0.expires > started && $0.recoveryMember == nil
        })
        #expect(pending.items.contains {
            $0.id == withdrawnInvite && $0.role == .guest && $0.expires > started && $0.recoveryMember == nil
        })
        let withdrawal: Membership.Receipt = try await api.call("withdraw", ["id":withdrawnInvite])
        #expect(withdrawal.withdrawn == true)
        try await requireDenied { let _: Joined = try await withdrawn.call("join") }
        do {
            let _: Membership.Receipt = try await api.call("withdraw", ["id":withdrawnInvite])
            Issue.record("A withdrawn invitation should not be withdrawn again")
        } catch let failure as ServiceConnection.Failure {
            #expect(failure.code == 404)
        }

        let joined: Joined = try await invitee.call("join")
        credentials.append(joined.token)
        let member = try access(joined.token)
        let identity = try await member.capabilities()
        #expect(identity.workspace == owner.id && identity.member == joined.id && identity.role == "member")
        let pendingAfterJoin: ServiceConnection.ListPage<Membership.Invitation> = try await api.call("invitations")
        #expect(!pendingAfterJoin.items.contains { [memberInvite, withdrawnInvite].contains($0.id) })
        try await requireDenied { let _: ServiceConnection.ListPage<Membership.Invitation> = try await member.call("invitations") }
        try await requireDenied { let _: Membership.AuditPage = try await member.call("audit") }
        let (_, guestInvite) = try await invite("guest")
        let guestJoined: Joined = try await guestInvite.call("join")
        credentials.append(guestJoined.token)
        let guest = try access(guestJoined.token)
        let guestRole = try await guest.capabilities().role
        #expect(guestRole == "guest")
        try await requireDenied { let _: Membership.Grant = try await guest.call("pair") }
        let guestSearchEmpty = try await guest.search("正文").isEmpty
        #expect(guestSearchEmpty)
        let ended: Membership.Receipt = try await api.call("revoke", ["id":guestJoined.id])
        #expect(ended.revoked == true)
        try await requireDenied { _ = try await guest.capabilities() }

        // Confirm expiration without changing the system clock or service database.
        let (expiringID, expiringInvite) = try await invite("guest", seconds:5)
        let expiresPage: ServiceConnection.ListPage<Membership.Invitation> = try await api.call("invitations")
        let expires = try #require(expiresPage.items.first(where:{ $0.id == expiringID })?.expires)
        let expiringJoined: Joined = try await expiringInvite.call("join")
        credentials.append(expiringJoined.token)
        let expiringGuest = try access(expiringJoined.token)
        let expiringRole = try await expiringGuest.capabilities().role
        #expect(expiringRole == "guest")
        let untilExpiry = Double(expires) - Date().timeIntervalSince1970
        if untilExpiry > 0 { try await Task.sleep(for:.seconds(untilExpiry + 0.05)) }
        try await requireDenied { _ = try await expiringGuest.capabilities() }

        let memberDocument = "membership-private-" + joined.id
        _ = try await member.save(id:memberDocument, base:0, title:"合成私人稿", body:"合成私人正文", request:"create")
        await #expect(throws:ServiceConnection.Failure.self) { _ = try await api.read(memberDocument) }
        let (firstID, first) = try await pair(member, label:"合成 Mac")
        let (secondID, second) = try await pair(member, label:"合成手机")
        let deviceIsPaired = try await first.capabilities().paired
        let firstCanRead = try await first.read(memberDocument).id == memberDocument
        #expect(deviceIsPaired && firstCanRead)
        try await requireDenied { let _: Membership.AuditPage = try await first.call("audit") }
        let owned: ServiceConnection.ListPage<Membership.Device> = try await member.call("devices")
        #expect(Set(owned.items.map(\.id)) == [firstID, secondID])
        let single: Membership.Receipt = try await member.call("unpair", ["id":firstID])
        #expect(single.revoked == true)
        try await requireDenied { _ = try await first.read(memberDocument) }
        let survivingDevice = try await second.capabilities().member
        let survivingMember = try await member.capabilities().member
        #expect(survivingDevice == joined.id && survivingMember == joined.id)
        let remaining: ServiceConnection.ListPage<Membership.Device> = try await member.call("devices")
        #expect(remaining.items.map(\.id) == [secondID])

        let revoked: Membership.Receipt = try await api.call("revoke", ["id":joined.id])
        #expect(revoked.revoked == true)
        try await requireDenied { _ = try await member.capabilities() }
        try await requireDenied { _ = try await second.capabilities() }
        let abandoned: Membership.Grant = try await api.call("recover_member", ["id":joined.id])
        let abandonedCode = try #require(abandoned.invitation)
        credentials.append(abandonedCode)
        let canceled: Membership.Receipt = try await api.call("withdraw", ["id":abandoned.id])
        #expect(canceled.withdrawn == true)
        try await requireDenied { _ = try await member.recoverMember(invitation:abandonedCode) }
        let recovery: Membership.Grant = try await api.call("recover_member", ["id":joined.id])
        guard let recoveryCode = recovery.invitation else { throw ServiceConnection.Failure(code:400) }
        credentials.append(recoveryCode)
        let recoveryList: ServiceConnection.ListPage<Membership.Invitation> = try await api.call("invitations")
        #expect(recoveryList.items.contains { $0.id == recovery.id && $0.role == .member && $0.recoveryMember == joined.id })
        #expect(!recoveryList.items.contains { $0.id == abandoned.id })
        try await requireDenied { let _: Joined = try await access(recoveryCode).call("join") }
        try await requireDenied { _ = try await api.recoverMember(invitation:recoveryCode) }

        let candidate = try ServiceConnection.makeRecoveryCredential()
        credentials.append(candidate)
        let restored = try access(candidate)
        let dropReceipt = try ServiceConnection(address:address, token:joined.token) { request in
            let (data, response) = try await ServiceConnection.transmit(request)
            if request.url?.lastPathComponent == "recover_join", (response as? HTTPURLResponse)?.statusCode == 200 {
                throw URLError(.networkConnectionLost)
            }
            return (data, response)
        }
        let reconciled = try await dropReceipt.completeMemberRecovery(invitation:recoveryCode, next:candidate,
                                                                      replacement:restored)
        #expect(reconciled?.member == joined.id)
        let restoredMember = try await restored.capabilities().member
        let retainedBody = try await restored.read(memberDocument).body
        #expect(restoredMember == joined.id && retainedBody == "合成私人正文")
        let pendingAfterRecovery: ServiceConnection.ListPage<Membership.Invitation> = try await api.call("invitations")
        #expect(!pendingAfterRecovery.items.contains { $0.id == recovery.id })
        try await requireDenied { _ = try await member.recoverMember(invitation:recoveryCode, next:candidate) }
        try await requireDenied { _ = try await member.capabilities() }
        try await requireDenied { _ = try await second.capabilities() }
        let restoredDevices: ServiceConnection.ListPage<Membership.Device> = try await restored.call("devices")
        #expect(restoredDevices.items.isEmpty)
        await #expect(throws:ServiceConnection.Failure.self) { _ = try await api.read(memberDocument) }
        let newCredential = try ServiceConnection.makeRecoveryCredential()
        credentials.append(newCredential)
        let rotated: Rotation = try await restored.call("rotate", ["next":newCredential])
        #expect(rotated.rotated)
        try await requireDenied { _ = try await restored.capabilities() }
        let rotatedMember = try await access(newCredential).capabilities().member
        #expect(rotatedMember == joined.id)

        let audit: Membership.AuditPage = try await api.call("audit")
        let events = audit.events.filter { $0.seq > lastSequence }
        let sequences = events.map(\.seq)
        #expect(sequences == sequences.sorted(by:>) && Set(sequences).count == sequences.count)
        #expect(events.allSatisfy { $0.at >= started && $0.at <= Int(Date().timeIntervalSince1970) })
        func recorded(_ action: String, _ result: String, actor: String? = nil, target: String? = nil) -> Bool {
            events.contains { event in
                event.action == action && event.result == result && (actor == nil || event.actor == actor)
                    && (target == nil || event.target == target)
            }
        }
        #expect(recorded("invite","success",actor:owner.info.member,target:memberInvite))
        #expect(recorded("join","success",actor:joined.id,target:memberInvite))
        #expect(recorded("withdraw","success",actor:owner.info.member,target:withdrawnInvite))
        #expect(recorded("join","denied",target:withdrawnInvite))
        #expect(recorded("withdraw","failed",actor:owner.info.member,target:withdrawnInvite))
        #expect(recorded("guest_expired","denied",actor:expiringJoined.id,target:expiringJoined.id))
        #expect(recorded("unpair","success",actor:joined.id,target:firstID))
        #expect(recorded("revoke","success",actor:owner.info.member,target:joined.id))
        #expect(recorded("recover_member","success",actor:owner.info.member,target:joined.id))
        #expect(recorded("withdraw","success",actor:owner.info.member,target:abandoned.id))
        #expect(recorded("recover_join","denied",actor:joined.id,target:abandoned.id))
        #expect(recorded("recover_join","denied",actor:owner.info.member,target:recovery.id))
        #expect(recorded("recover_join","success",actor:joined.id,target:recovery.id))
        #expect(recorded("rotate","success",actor:joined.id,target:joined.id))
        for event in events {
            let fields = [event.actor, event.action, event.target, event.result ?? ""]
            let safe = !fields.contains { field in credentials.contains { field.contains($0) }
                || field.contains("合成私人正文") || field.contains("合成私人稿") }
            #expect(safe)
        }
    }

    @MainActor private func attachmentRoundTrip(_ sync: ServiceSync) async throws {
        let location = sync.library.location
        let api = sync.link.api
        let original = Data("Spark attachment fixture\n".utf8)
        let selectedFile = location.folder.appendingPathComponent("selected.txt")
        let unselectedFile = location.folder.appendingPathComponent("unselected.txt")
        try original.write(to:selectedFile)
        try Data("Unselected fixture\n".utf8).write(to:unselectedFile)
        let selected = try ServiceAttachments(selected:[selectedFile])
        var article = Article(id:"attachment-fixture",kind:"信息",source:"fixture",title:"附件联调样例",summary:"",
                              sections:["初始正文"])
        let plan = ServiceSync.Outgoing(article)
        let sent = try await sync.send(plan,attachments:selected)
        #expect(sent.rev == 1)

        // With no local receipt, this retries the original put against the loopback service.
        let reopened = ServiceSync(link:sync.link,library:sync.library,book:SyncReceipts(nil))
        let replay = try await reopened.send(plan,attachments:selected)
        #expect(replay.id == sent.id && replay.rev == sent.rev)
        #expect(try await api.search(article.title).map(\.id) == [sent.id])

        let preview = try sync.previewDownload(await api.read(sent.id))
        #expect(preview.revision == sent.rev)
        #expect(preview.body == plan.body)
        #expect(preview.attachments.items.map(\.name) == [selectedFile.lastPathComponent])
        #expect(preview.attachments.items.map(\.sha256) == ["b2d611908f8ae6025e7a2a2c4886c38d147e1ebd838d088df721dd8e5235dc7f"])
        let saved = try await sync.confirmDownload(preview)
        let folder = try #require(saved.attachmentFolder)
        let files = try FileManager.default.contentsOfDirectory(atPath:folder.path)
        try #require(files.count == 1)
        let fileName = try #require(files.first)
        let downloadedFile = folder.appendingPathComponent(fileName)
        #expect(try Data(contentsOf:downloadedFile) == original)
        let savedText = try LibraryWriter.latest(location,path:saved.path)
        #expect(savedText.contains("初始正文"))
        #expect(savedText.contains("<\(folder.lastPathComponent)/\(fileName)>"))

        article.sections = ["仅更新正文"]
        let updated = try await reopened.send(article)
        #expect(updated.id == sent.id && updated.rev == 2)
        let updatedPreview = try sync.previewDownload(await api.read(sent.id))
        #expect(updatedPreview.revision == updated.rev && updatedPreview.body == "仅更新正文")
        #expect(updatedPreview.attachments.fingerprint == preview.attachments.fingerprint)
        #expect(updatedPreview.attachments.items.map(\.bytes) == [original])

        // Change only the local attachment, keeping its size and the Markdown unchanged.
        let localEdit = Data("Spark attachment edited!\n".utf8)
        try #require(localEdit.count == original.count)
        try localEdit.write(to:downloadedFile,options:.atomic)
        await #expect(throws:LibraryWriter.Conflict.self) {
            _ = try await sync.confirmDownload(updatedPreview)
        }
        let copy = try await sync.confirmDownload(updatedPreview,separateCopy:true)
        #expect(copy.path != saved.path)
        let copyFolder = try #require(copy.attachmentFolder)
        #expect(try Data(contentsOf:copyFolder.appendingPathComponent(fileName)) == original)
        #expect(try LibraryWriter.latest(location,path:copy.path).contains("仅更新正文"))
        #expect(try LibraryWriter.latest(location,path:saved.path) == savedText)
        #expect(try Data(contentsOf:downloadedFile) == localEdit)
    }
}
