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

    @Test(.enabled(if:ProcessInfo.processInfo.environment["SPARK_TEST_SERVICES"] != nil))
    @MainActor func liveServices() async throws {
        let root = try #require(ProcessInfo.processInfo.environment["SPARK_TEST_SERVICES"])
        var spaces = Set<String>()
        for mode in ["team","cloud"] {
            let dir = URL(fileURLWithPath:root).appendingPathComponent(mode)
            let address = try String(contentsOf:dir.appendingPathComponent("address"),encoding:.utf8)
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
            try sync.accept(current)
            try sync.accept(current)
            let path = sync.copyPath("doc")
            _ = try await api.save(id:"doc",base:1,title:"新标题",body:"正文"+mode,request:"rename")
            let renamed = try await api.read("doc")
            try sync.accept(renamed)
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
            await #expect(throws:ServiceConnection.Failure.self) {
                _ = try await api.save(id:"doc",base:0,title:"old",body:"conflict",request:"other")
            }
            struct Pair:Decodable {let id,pairing:String}
            let pair:Pair = try await api.call("pair")
            let code = try ServiceConnection(address:address,token:pair.pairing)
            struct Device:Decodable {let id,token:String}
            let device:Device = try await code.call("redeem",["label":"Mac"])
            let peer = try ServiceConnection(address:address,token:device.token)
            let listed = try await peer.search("正文")
            #expect(listed.count == 1)
            struct Revoked:Decodable {let revoked:Bool}
            let _:Revoked = try await api.call("unpair",["id":device.id])
            await #expect(throws:ServiceConnection.Failure.self) { _ = try await peer.read("doc") }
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
        }
    }
}
