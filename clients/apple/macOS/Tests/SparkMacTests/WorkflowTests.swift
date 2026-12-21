import Foundation
import Testing
@testable import SparkMac

struct WorkflowTests {
    func root() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("Flow-\(UUID())")
        try FileManager.default.createDirectory(at:dir.appendingPathComponent("Spark"),withIntermediateDirectories:true)
        return dir
    }

    @Test func createEditConflictAndBackup() async throws {
        let url = try root()
        let loc = try LibraryLocation(url)
        let lib = try await LocalLibrary.load(LocalLibrary.scan(loc))
        let path = LibraryWriter.path(lib,kind:"随手记",title:"测试")
        let note = LibraryWriter.document("测试",kind:"随手记",source:"本机",body:"==摘要==[^note-1]\n\n[^note-1]: 批注")
        try LibraryWriter.write(loc,path:path,text:note)
        #expect(throws:(any Error).self) { try LibraryWriter.write(loc,path:path,text:"覆盖") }
        try LibraryWriter.write(loc,path:path,text:note+"\n下一段",expected:note)
        #expect(throws:(any Error).self) { try LibraryWriter.write(loc,path:path,text:"冲突",expected:note) }
        let folder = url.appendingPathComponent(path).deletingLastPathComponent()
        let files = try FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil)
        let backup = try #require(files.first { $0.pathExtension == "bak" })
        #expect(try String(contentsOf:backup,encoding:.utf8) == note)
        let new = try await LocalLibrary.load(LocalLibrary.scan(loc))
        #expect(new.articles.count == 1)
        #expect(new.articles[0].excerpts.first?.comment == "批注")
        #expect(new.articles[0].matches("下一段"))
        for bad in ["../test.md","Spark/保险箱/a.md","Spark/.git/a.md","/tmp/a.md"] {
            #expect(throws:(any Error).self) { try LibraryWriter.write(loc,path:bad,text:"越界") }
        }
        let outside = try root()
        try FileManager.default.createSymbolicLink(at:url.appendingPathComponent("Spark/旁路"),withDestinationURL:outside)
        #expect(throws:(any Error).self) { try LibraryWriter.write(loc,path:"Spark/旁路/x.md",text:"越界") }
        #expect(!FileManager.default.fileExists(atPath:outside.appendingPathComponent("x.md").path))
    }
    @Test func subscriptionsAndReview() async throws {
        let location = try LibraryLocation(root())
        let lib = try await LocalLibrary.load(LocalLibrary.scan(location))
        let rss = Data(#"<rss><channel><item><title>量子网络</title><guid>abc</guid><description>通信实验</description><enclosure url="https://example.invalid/p.mp3"/></item></channel></rss>"#.utf8)
        let atom = Data(#"<feed><entry><id>7</id><title>新资料</title><link href="https://example.invalid/doc"/><summary>会议笔记</summary></entry></feed>"#.utf8)
        for kind in ["播客","会议","信息"] {
            let feed = Subscription(title:"样例",kind:kind,url:URL(string:"https://example.invalid/" + kind)!)
            let data = kind == "播客" ? rss : atom
            #expect(try LocalTasks.sync(feed,library:lib,data:data) == 1)
            #expect(try LocalTasks.sync(feed,library:lib,data:data) == 0)
        }
        let updated = try await LocalLibrary.load(LocalLibrary.scan(location))
        #expect(updated.articles.count == 3)
        let hits = await LocalTasks.evidence("量子网络",items:updated.articles)
        #expect(hits.first?.kind == "播客")
        #expect(hits.first?.matches("p.mp3") == true)
        let path = LibraryWriter.path(updated,kind:"报告",title:"阅读复盘")
        #expect(path.hasPrefix("Spark/报告/复盘/"))
        try LibraryWriter.write(location,path:path,text:"## 本周回顾")
        let result = try await LocalLibrary.load(LocalLibrary.scan(location))
        #expect(result.articles.contains { $0.kind == "报告" })
        #expect(throws:(any Error).self) { try FeedParser().parse(Data("<html/>".utf8)) }
        #expect(!LocalTasks.valid(URL(string:"file:///tmp")!))
    }
}
