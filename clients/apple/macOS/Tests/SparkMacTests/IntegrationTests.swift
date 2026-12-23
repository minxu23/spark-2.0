import Foundation
import Testing
@testable import SparkMac

@Suite(.serialized) struct IntegrationTests {
    @Test @MainActor func shelf() async throws {
        let dir = try WorkflowTests().root()
        let loc = try LibraryLocation(dir)
        for name in ["notes","speech","transcripts"] {
            let body = name == "notes" ? "--- [整理稿](<../speech/The Talk.md>) · [完整文字记录](<../transcripts/The Talk.md>)" : "**[0:00](https://example.org)** Today we talk."
            try LibraryWriter.write(loc,path:"Spark/播客/Studio/"+name+"/20261027_The Talk.md",text:"# The Talk\n\n"+body)
        }
        try LibraryWriter.write(loc,path:"Spark/剪藏/20261101_The Talk.md",text:"---\nstarred: true\n---\n# The Talk\n\n**核心结论**\n\n另一篇")
        let lib = try await LocalLibrary.load(LocalLibrary.scan(loc))
        let ws = Workspace(local:lib)
        #expect(lib.articles.count == 2)
        #expect(lib.articles.first?.summary == "另一篇")
        #expect(lib.articles.last?.documents.count == 3)
        #expect(lib.articles.last?.summary == "Today we talk.")
        ws.shelfOrder = "最早在前"
        #expect(ws.filteredShelf(lib.articles).first?.kind == "播客")
        ws.libraryScope = "星标"
        #expect(ws.filteredShelf(lib.articles).map(\.kind) == ["剪藏"])
        #expect(Set(Article.shelfTabs).isDisjoint(with: ["星标", "稍后再读", "报告"]))
    }
    @Test @MainActor func dynamicPage() async throws {
        let page = try await WebCapture().capture(URL(string:"https://example.org/")!, fixture:"""
        <nav>广告</nav><main><h1>标题</h1><article><p>初始</p></article></main>
        <script>setTimeout(()=>document.querySelector('article').innerHTML='<p>延迟正文</p><a href="/link">链接</a><table><tr><th>年份</th></tr><tr><td>2030</td></tr></table>',500)</script>
        """)
        #expect(page.title == "标题")
        #expect(page.markdown.contains("延迟正文"))
        #expect(page.markdown.contains("https://example.org/link"))
        #expect(page.markdown.contains("2030"))
        #expect(!page.markdown.contains("广告"))
    }
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_NETWORK_TEST"] == "1"))
    func liveFeeds() async throws {
        let loc = try LibraryLocation(WorkflowTests().root())
        let lib = try await LocalLibrary.load(LocalLibrary.scan(loc))
        for (name,url) in [("信息","https://www.swift.org/atom.xml"),("播客","https://feeds.npr.org/510289/podcast.xml")] {
            let feed = Subscription(title:name,kind:name,url:URL(string:url)!)
            let data = try await LocalTasks.fetch(feed.url)
            let n = try LocalTasks.sync(feed,library:lib,data:data)
            print("订阅",name,n)
            #expect(n > 0)
            #expect(try LocalTasks.sync(feed,library:lib,data:data) == 0)
        }
    }
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_ASR_TEST"] == "1"))
    func audioVideo() async throws {
        let loc = try LibraryLocation(WorkflowTests().root())
        let root = URL(fileURLWithPath:ProcessInfo.processInfo.environment["SPARK_MEDIA_FIXTURE"]!)
        for ext in ["wav","mp4"] {
            try FileManager.default.copyItem(at:root.appendingPathComponent("voice."+ext),to:loc.folder.appendingPathComponent("Spark/voice."+ext))
        }
        let lib = try await LocalLibrary.load(LocalLibrary.scan(loc))
        #expect(try await Transcription.scan(lib) == 2)
        #expect(try await Transcription.scan(lib) == 0)
        let fresh = try await LocalLibrary.load(LocalLibrary.scan(loc))
        #expect(fresh.articles.count == 2)
        #expect(fresh.articles.allSatisfy { $0.matches("library") })
    }

    @Test @MainActor func repairReferences() async throws {
        let loc = try LibraryLocation(WorkflowTests().root())
        try LibraryWriter.write(loc,path:"Spark/论文/a.md",text:"# Quantum computing\n\nThe device has 36 qubits.")
        let ws = Workspace(local:try await LocalLibrary.load(LocalLibrary.scan(loc)))
        var calls = 0, stages:[String] = []
        let result = try await ReviewAgent.answer("技术路线",workspace:ws,progress:{ stages.append($0) }) { _,context in
            calls += 1
            if calls == 1 { return "Quantum" }
            #expect(context.contains("36 qubits"))
            return calls == 2 ? "[9]" : "36 [1]"
        }
        #expect(result.0 == "36 [1]")
        #expect(calls == 3 && stages.count == 4)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_MODEL_TEST"] == "1"))
    @MainActor func localModel() async throws {
        let loc = try LibraryLocation(WorkflowTests().root())
        try LibraryWriter.write(loc,path:"Spark/论文/a.md",text:"# Quantum computing\n\nThe device has 36 qubits.")
        let ws = Workspace(local:try await LocalLibrary.load(LocalLibrary.scan(loc)))
        let result = try await ReviewAgent.answer("How many qubits does the Quantum device have?",workspace:ws,progress:{ _ in }) {
            try await LocalTasks.ask($0,context:$1,model:"qwen3.8:27b-mlx")
        }
        #expect(result.0.contains("36"))
    }
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_NETWORK_TEST"] == "1"))
    @MainActor func worker() async throws {
        let defaults = UserDefaults(suiteName:testSuite("spark.test."+UUID().uuidString))!
        let loc = try LibraryLocation(WorkflowTests().root())
        let jobs = LibraryJobs(loc,defaults:defaults)
        jobs.subscriptions = [Subscription(title:"Swift",kind:"信息",url:URL(string:"https://www.swift.org/atom.xml")!,automatic:true)]
        await BackgroundRefresh.run(defaults)
        let empty = try await LocalLibrary.scan(loc)
        #expect(empty.files.isEmpty)
        defaults.set(try JSONEncoder().encode(loc),forKey:BackgroundRefresh.key)
        await BackgroundRefresh.run(defaults)
        let refreshed = try await LocalLibrary.load(LocalLibrary.scan(loc))
        #expect(!refreshed.articles.isEmpty)
        #expect(refreshed.articles.allSatisfy { $0.source == "Swift" })
    }

    @Test @MainActor func meetingNavigation() async throws {
        let loc = try LibraryLocation(WorkflowTests().root())
        for name in ["Alpha Summit","Beta Forum"] {
            for i in 1...2 {
                try LibraryWriter.write(loc,path:"Spark/会议/\(name)/\(i).md",text:"# Talk \(i)\n\n正文")
            }
        }
        let lib = try await LocalLibrary.load(LocalLibrary.scan(loc))
        let ws = Workspace(local:lib)
        ws.libraryScope = "会议"
        #expect(Meeting.grouped(ws.shelfItems).count == 2)
        ws.meetingName = "Alpha Summit"
        #expect(ws.shelfItems.count == 2)
        ws.open(try #require(ws.shelfItems.first))
        #expect(ws.selected != nil)
        ws.libraryScope = "全部"
        #expect(ws.meetingName == nil)
        #expect(ws.shelfItems.count == 4)
    }
}
