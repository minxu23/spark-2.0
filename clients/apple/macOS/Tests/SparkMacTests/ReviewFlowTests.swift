import AppKit
import NaturalLanguage
import SwiftUI
import Testing
import WebKit
@testable import SparkMac

@MainActor struct ReviewFlowTests {
    func library() async throws -> LocalLibrary {
        let loc=try LibraryLocation(WorkflowTests().root())
        for title in ["Study A","Study B","Other"] {
            let body=title=="Other" ? "Unrelated" : "Evidence from \(title)"
            try LibraryWriter.write(loc,path:"Spark/信息/"+title+" #1.md",text:"# \(title)\n\n"+body)
        }
        return try await LocalLibrary.load(LocalLibrary.scan(loc))
    }

    @Test func evidenceAndReport() async throws {
        _ = NSApplication.shared
        let lib=try await library()
        let prefs=try #require(UserDefaults(suiteName:testSuite("review."+UUID().uuidString)))
        let ws=Workspace(local:lib,defaults:prefs)
        let jobs=try #require(ws.jobs)
        let studies=ws.articles.filter{$0.title.hasPrefix("Study")}
        #expect(studies.count==2)
        ws.selection=Set(studies.map(\.id))
        var locations=[String:Int]()
        let answer=try await ReviewAgent.answer("Compare",workspace:ws,evidence:{locations=$0},progress:{_ in}) {_,data in
            #expect(!data.contains("Unrelated"))
            return data.isEmpty ? "Evidence" : "Compare [1] [2]"
        }
        let item=try #require(answer.1.first)
        let idx=try #require(locations[item.id])
        let anchor=try #require(EvidenceAnchor(item,block:idx))
        var edited=item
        edited.sections[idx]="Changed"
        #expect(anchor.locate(in:edited)==nil)
        edited.sections=[item.sections[idx],item.sections[idx]]
        #expect(anchor.locate(in:edited)==nil)
        let turn=ReviewTurn(text:answer.0,sources:[item.id,"missing",answer.1[1].id],anchors:[item.id:anchor])
        jobs.turns=[turn]
        jobs.provider = .router
        jobs.planner="planner"
        jobs.model="answer"
        jobs.provider = .claude
        jobs.model="other"
        let next=LibraryJobs(lib.location,defaults:prefs)
        #expect(next.model=="other")
        next.provider = .router
        #expect(next.model=="answer" && next.planner=="planner")
        #expect(next.turns.first?.anchors?[item.id]?.digest==anchor.digest)
        let other=try LibraryLocation(WorkflowTests().root())
        #expect(LibraryJobs(other,defaults:prefs).turns.isEmpty)
        let report=LibraryWriter.path(lib,kind:"报告",title:"实验")
        let body=ReviewReport.draft(studies,workspace:ws,turn:turn,path:report)
        #expect(body.contains("[2] 来源已不在当前资料库") && body.contains("[3] "+answer.1[1].title))
        let link=try #require(body.firstMatch(of:/\]\(<([^>]+)>\)/))
        #expect(lib.linkedDocument(String(link.1),from:report)?.0.id==item.id)
        try LibraryWriter.write(lib.location,path:report,text:body)
        try LibraryWriter.write(lib.location,path:report,text:body+"\n\n追加版本",expected:body)
        let refreshed=try await LocalLibrary.load(LocalLibrary.scan(lib.location))
        #expect(refreshed.articles.contains{$0.kind=="报告" && $0.matches("追加版本")})
        ws.go(.review)
        ws.cite(item,try #require(anchor.locate(in:item)))
        let reader=RichArticle(workspace:ws,article:item,library:lib,style:ReaderPreferences.Layout(),green:false,night:false,jump:nil,pdf:.constant(nil),external:.constant(nil),failed:.constant(false))
        let coordinator=reader.makeCoordinator()
        let web=coordinator.makeView()
        web.frame=NSRect(x:0,y:0,width:810,height:450)
        let window=NSWindow(contentRect:web.frame,styleMask:.borderless,backing:.buffered,defer:false)
        window.isReleasedWhenClosed=false
        window.contentView=web
        defer {RichArticle.dismantleNSView(web,coordinator:coordinator);window.close()}
        for _ in 0..<200 {
            if coordinator.loaded || coordinator.lastError != nil {break}
            try await Task.sleep(for:.milliseconds(30))
        }
        let focus=try await web.evaluateJavaScript("document.querySelector('.focused')?.textContent || ''") as? String
        #expect(focus==item.sections[idx])
        // The landing place has a wash that goes away, not a frame.
        let frame=try await web.evaluateJavaScript("""
            (()=>{const s=getComputedStyle(document.querySelector('.focused'));return s.outlineStyle+' '+s.animationName})()
            """) as? String
        #expect(frame=="none landed")
        ws.back()
        #expect(ws.route.space == .review && ws.selected==nil)
    }

    @Test func numberedPassages() async throws {
        let workspace=Workspace(local:try await library())
        var article=Article(id:"episode",kind:"播客",source:"测试",title:"比较",summary:"",sections:["Evidence A","Evidence B"])
        article.parts=[.init(label:"小结",index:0),.init(label:"文字记录",index:1)]
        article.documents=[.init(path:"Spark/播客/a.md",markdown:"Evidence A"),.init(path:"Spark/播客/b.md",markdown:"Evidence B")]
        var references=[String:EvidenceAnchor]()
        var attempts=0
        let answer=try await ReviewAgent.answer("比较",workspace:workspace,selection:[article],references:{references=$0},progress:{_ in}) { _,context in
            attempts+=1
            if attempts==1 {return "Evidence"}
            #expect(context.contains("[1.2] Evidence B"))
            return attempts==2 ? "[1]" : "后段 [1.2]"
        }
        #expect(attempts==3)
        #expect(references["1.2"]?.locate(in:article)?.part==1)
        let turn=ReviewTurn(text:answer.0,sources:[article.id],references:references)
        let report=ReviewReport.draft([article],workspace:workspace,turn:turn,path:"output/复盘/doc.md")
        #expect(report.contains("/b.md>") && !report.contains("/a.md>"))
    }

    @Test func onDeviceSimilarity() async throws {
        let first=Article(id:"a",kind:"论文",source:"样本",title:"Research on renewable energy",summary:"Solar panels convert sunlight into electricity for homes and schools.",sections:[])
        let second=Article(id:"b",kind:"论文",source:"样本",title:"Research on renewable energy",summary:"Solar panels convert sunlight into electricity for homes and offices.",sections:[])
        let matches=await PeriodicReview.related(first,in:[first,second])
        let top=try #require(matches.first)
        #expect(top.id==second.id)
        print("RELATED",top.reason)
        if NLEmbedding.sentenceEmbedding(for:.english) != nil {
            #expect(top.reason.contains("语义"))
        } else {
            #expect(top.reason.contains("关键词"))
        }
    }

    @Test func periodicAndActions() async throws {
        let lib=try await library()
        let ws=Workspace(local:lib)
        let a=try #require(ws.articles.first{$0.title=="Study A"})
        let choices=await PeriodicReview.related(a,in:ws.articles,semantic:false)
        #expect(choices.first?.item.title=="Study B")
        #expect(choices.first?.reason.contains("关键词")==true)
        let now=Date()
        #expect(BriefScope(lib.articles,now:now).fresh.count==3)
        #expect(BriefScope(lib.articles,now:now.addingTimeInterval(172800)).fresh.isEmpty)
        for weekly in [true,false] {
            #expect(try PeriodicReview.generate(lib,weekly:weekly,now:now))
            #expect(try !PeriodicReview.generate(lib,weekly:weekly,now:now))
        }
        let ids=Set(ws.articles.filter{$0.id != a.id}.map(\.id))
        for verb in ["折叠","展开","加标签","星标"] {ws.applyOrganization(ids,action:verb,tag:"样例")}
        #expect(ws.stars==ids)
        #expect(ws.articles.filter{$0.tags.contains("样例")}.count==2)
        for _ in 0..<4 {ws.undoOrganization()}
        #expect(ws.stars.isEmpty && ws.jobs?.organization.history.isEmpty==true)
        #expect(!ws.articles.contains{$0.tags.contains("样例")})
    }
}
