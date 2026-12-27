import SwiftUI
import Testing
import AppKit
@testable import SparkMac

@MainActor struct ShelfTests {
    @Test func playbackAndRestoration() throws {
        let defaults = try #require(UserDefaults(suiteName:testSuite("shelf.tests."+UUID().uuidString)))
        let x = Article(id:"new",kind:"播客",source:"播客/节目",title:"单集",summary:"",sections:[])
        let audio = ShelfAudio()
        audio.configure(defaults,key:"position")
        audio.active=x.id
        audio.duration=4080
        audio.seek(-1)
        #expect(audio.position==0)
        audio.seek(9999)
        #expect(audio.position==4080)
        audio.seek(1540)
        audio.seek(.nan)
        audio.close()
        let next=ShelfAudio()
        next.configure(defaults,key:"position")
        next.restore([x])
        #expect(next.active==x.id)
        #expect(ShelfPlayer.stamp(next.elapsed(x))=="25:40")
        #expect(ShelfPlayer.stamp(4080)=="68:00")
        let slider=PlaybackSlider.Control()
        slider.maxValue=4080
        slider.doubleValue=1540
        var preview=0.0, committed=0.0
        slider.changed={ t,done in if done { committed=t } else { preview=t } }
        slider.trackingPosition=true
        slider.updateTime()
        #expect(preview==1540 && committed==0)
        slider.trackingPosition=false
        slider.updateTime()
        #expect(committed==1540)
    }

    @Test func podcastWithoutHistory() {
        let ws=Workspace()
        let shows=(0..<8).map { i in
            Article(id:"legacy-\(i)",kind:"播客",source:"播客/独立节目\(i)/notes",title:"第\(i)期",summary:"摘要",sections:[])
        }
        let catalog=ws.catalog
        catalog.refresh(shows)
        let variants=shows.map { ShowArt.variantIndex($0.showName,catalog:catalog) }
        #expect(Set(variants).count==shows.count)
        let fresh=ShelfCatalog()
        let seeded=ShowArt.names.enumerated().map { i,name in
            Article(id:"base-\(i)",kind:"播客",source:name,title:"一期",summary:"",sections:[])
        }
        fresh.refresh(seeded+shows)
        #expect(ShowArt.variantIndex(shows[0].showName,catalog:fresh)==6)
        #expect(catalog.featuredEpisode(shows,library:nil,history:[],spots:[:])?.id==shows[0].id)
        let older=shows[4].id
        #expect(catalog.featuredEpisode(shows,library:nil,history:[older],spots:[older:.init(part:0,block:4,percent:22)])?.id==older)
        #expect(catalog.featuredEpisode(shows,library:nil,history:[older],spots:[older:.init(part:0,block:4,percent:100)])?.id==shows[0].id)
        let meta=ShelfMetadata(["时长":"50:17","播出":"2026-11-09","链接":"https://example.org/episode"])
        #expect(meta.seconds==3017 && meta.published != nil && meta.episodeURL != nil)
        #expect(ShelfMetadata(["链接":"file:///tmp/audio"]).episodeURL==nil)
        #expect(Article.shelfSummary(["- 发布时间：昨天\n- 收录时间：今天","> 节目简介"],title:"本期")=="节目简介")
    }

    @Test func browsing() async throws {
        #expect(Article.shelfTabs == ["全部", "随手记", "剪藏", "论文", "信息", "报告", "简报"])
        #expect(Article.sidebarShelves == ["会议", "播客"])
        let ws=Workspace()
        let catalog=ws.catalog
        var x=Article(id:"e",kind:"会议",source:"会议/OCP 2026",title:"演讲",summary:"",sections:[])
        x.meta=ShelfMetadata(["speaker":"Ada","topic":"芯片","duration":"1:08:00"])
        #expect(x.meta.seconds==4080)
        #expect(x.edition=="OCP · 2026")
        catalog.view.family="OCP"
        catalog.view.year="2026"
        catalog.view.limit=48
        ws.shelfQuery="OCP"
        catalog.drill(x.edition,workspace:ws)
        #expect(ws.shelfQuery.isEmpty && catalog.accepts(x,workspace:ws))
        let last=Article(id:"b",kind:"会议",source:"会议/OCP 2025",title:"旧",summary:"",sections:[])
        #expect(!catalog.accepts(last,workspace:ws))
        catalog.back(ws)
        #expect(catalog.view.limit==48 && catalog.view.year=="2026" && ws.shelfQuery=="OCP")
        let results=try await ShelfPage.search([x],"Ada 芯片")
        #expect(results==["e"])
        catalog.reset()
        x.meta=ShelfMetadata(["authors":"[\"Ada\",\"Lee\"]","year":"2025","journal":"Nature"])
        #expect(x.meta.author=="Ada、Lee" && x.meta.venue=="Nature")
    }

    struct Sample:Decodable {
        let s,t,p,date,kind,subject:String
        let guest,format,extra:String?
        let id:Int
        let seen,noted:Bool
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_SHELF_FIXTURE"] != nil))
    func windows() async throws {
        let env = ProcessInfo.processInfo.environment
        let path = try #require(env["SPARK_SHELF_FIXTURE"])
        let folder = URL(fileURLWithPath:try #require(env["SPARK_SNAPSHOT_DIR"]))
        let rows = try JSONDecoder().decode([Sample].self,from:Data(contentsOf:URL(fileURLWithPath:path)))
        let root = try WorkflowTests().root()
        let sample = URL(fileURLWithPath:try #require(env["SPARK_MEDIA_FIXTURE"])).appendingPathComponent("audio.m4a")
        let media=root.appendingPathComponent("Spark/audio.m4a")
        try FileManager.default.copyItem(at:sample,to:media)
        let location=try LibraryLocation(root)
        let assets=try await LocalLibrary.scan(location).assets
        let today=try #require(Article.contentDate([:],"20261216"))
        var articles:[Article]=[]
        for x in rows {
            var date=today
            if x.kind=="信息" || x.kind=="播客" {
                let parts=x.date.split(whereSeparator:{!$0.isNumber}).compactMap{Int($0)}
                let time=x.kind=="信息" ? (x.extra ?? "").split(separator:":").compactMap{Int($0)} : [0,0]
                date=Calendar.current.date(from:.init(year:2026,month:parts[0],day:parts[1],hour:time[0],minute:time[1]))!
            }
            var a=Article(id:"row-\(x.id)",kind:x.kind,source:x.s,title:x.t,summary:x.p,sections:[x.p],modified:date)
            a.hasNotes=x.noted
            a.meta.subject=x.subject
            a.meta.speaker=x.guest ?? ""
            a.meta.format=x.format ?? ""
            if x.kind=="会议" || x.kind=="论文" { a.meta.year=x.date }
            if x.kind=="论文" { a.meta.author=x.s; a.meta.venue=x.extra ?? "" }
            if x.kind=="播客" {
                a.meta.seconds=(Int(x.extra ?? "") ?? 0)*60
                a.meta.audio="audio.m4a"
                a.documents=[.init(path:"Spark/episode.md",markdown:x.p)]
            }
            articles.append(a)
        }
        for (kind,topic,title,excerpt) in [
            ("剪藏","设计","为复杂工具留一条简单路径","把最常用的任务放在首屏，让用户随时知道自己在哪里。"),
            ("随手记","产品思考","阅读之后还剩下什么？","把摘录变成问题，再回到原文检查判断。"),
            ("简报","每日更新","算力增长，谁来提供下一度电？","今天从三个角度看数据中心的供电约束。"),
            ("报告","专题研究","模型推理成本与基础设施投资","对比近期论文、业绩电话会与产业访谈。")
        ] {
            for i in 0..<24 {
                var a=Article(id:"archive-\(kind)-\(i)",kind:kind,source:i%2==0 ? "研究室":"设计周刊",title:title+" · \(i+1)",summary:excerpt,sections:[excerpt],modified:today.addingTimeInterval(-Double(i)*3*86400))
                a.meta.subject=i%2==0 ? topic:"读书笔记"
                a.meta.reportState=i%2==0 ? "draft":"completed"
                articles.append(a)
            }
        }
        let library=LocalLibrary(location:location,articles:articles,skipped:0,assets:assets)
        // Independent windows must not share player teardown or navigation state.
        func windowModel(_ kind:String)->Workspace {
            let ws=Workspace(local:library)
            ws.libraryScope=kind
            ws.catalog.group(kind,true)
            ws.catalog.now=today
            ws.catalog.feeds=["Google DeepMind","Anthropic","MIT Technology Review","36氪"]
            ws.catalog.shows=["声东击西","硅谷 101","知行小酒馆","科技早知道"]
            ws.catalog.seen=Set(rows.filter(\.seen).map{"row-\($0.id)"})
            ws.recentlyRead=["row-16"]
            if kind=="播客" {
                ws.catalog.audio.active="row-0"
                ws.catalog.audio.position=1540
                ws.catalog.audio.duration=4080
            }
            return ws
        }
        let prefs=ReaderPreferences(defaults:nil)
        _=NSApplication.shared
        let fresh=Workspace(local:library)
        fresh.libraryScope="播客"
        fresh.catalog.group("播客",true)
        let episodes=articles.filter{$0.kind=="播客"}
        #expect(fresh.catalog.audio.active==nil)
        #expect(fresh.catalog.featuredEpisode(episodes,library:library,history:[],spots:[:])?.track(library) != nil)
        try await capture(WorkspaceView(workspace:fresh).environment(prefs),CGSize(width:1260,height:820),folder,"播客首次收听")
        for w in [1440,1260,1024] {
            for kind in ShelfCatalog.kinds {
                let ws=windowModel(kind)
                let size=CGSize(width:w,height:w==1440 ? 900:820)
                try await capture(WorkspaceView(workspace:ws).environment(prefs),size,folder,"\(w)"+kind)
            }
        }
        for kind in ShelfCatalog.kinds {
            for green in [false,true] {
                for dark in [true,false] where green || dark {
                    let style=ReaderPreferences(defaults:nil)
                    style.green=green
                    let name=(green ? "绿":"蓝")+(dark ? "深":"浅")+kind
                    try await capture(WorkspaceView(workspace:windowModel(kind)).environment(style),CGSize(width:1260,height:820),folder,name,dark:dark)
                }
            }
        }
        for w in [1440,1000] {
            let list=windowModel("会议")
            list.catalog.group("会议",false)
            try await capture(WorkspaceView(workspace:list).environment(prefs),CGSize(width:w,height:820),folder,"\(w)清单")
        }
        var ws=windowModel("播客")
        ws.catalog.audio.close()
        ws.catalog.view.mode="节目"
        let size=CGSize(width:1440,height:900)
        try await capture(WorkspaceView(workspace:ws).environment(prefs),size,folder,"节目目录")
        ws=windowModel("播客")
        ws.catalog.audio.close()
        ws.selection=["row-0"]
        ws.catalog.drill("硅谷 101",workspace:ws)
        try await capture(WorkspaceView(workspace:ws).environment(prefs),size,folder,"单档节目")
        ws=windowModel("会议")
        ws.selection=["row-0"]
        ws.catalog.view.mode="目录"
        ws.catalog.view.family="OCP Global Summit"
        try await capture(WorkspaceView(workspace:ws).environment(prefs),size,folder,"会议往届")
        ws.catalog.drill("OCP Global Summit · 2026",workspace:ws)
        try await capture(WorkspaceView(workspace:ws).environment(prefs),size,folder,"单场会议")
        ws.libraryScope="论文";ws.catalog.group("论文",true);ws.catalog.dense=true
        try await capture(WorkspaceView(workspace:ws).environment(prefs),size,folder,"论文紧凑")
        try await capture(ShelfFilters(ws:ws).environment(prefs),CGSize(width:448,height:358),folder,"论文筛选")
        ws.libraryScope="信息"
        try await capture(ShelfDirectory(ws:ws,items:ws.categoryItems,podcast:false).environment(prefs),CGSize(width:640,height:558),folder,"订阅目录")
    }

    func capture<V:View>(_ root:V,_ size:CGSize,_ folder:URL,_ name:String,dark:Bool=false) async throws {
        let view=NSHostingView(rootView:root.environment(\.colorScheme,dark ? .dark:.light).frame(width:size.width,height:size.height))
        let window=NSWindow(contentRect:CGRect(origin:.zero,size:size),styleMask:.borderless,backing:.buffered,defer:false)
        window.isReleasedWhenClosed=false
        window.appearance=NSAppearance(named:dark ? .darkAqua:.aqua)
        window.contentView=view
        defer {window.close()}
        window.displayIfNeeded()
        try await Task.sleep(for:.milliseconds(230))
        view.layoutSubtreeIfNeeded()
        let rep=try #require(view.bitmapImageRepForCachingDisplay(in:view.bounds))
        view.cacheDisplay(in:view.bounds,to:rep)
        let bytes=try #require(rep.representation(using:.png,properties:[:]))
        try bytes.write(to:folder.appendingPathComponent("原生"+name+".png"))
    }
}
