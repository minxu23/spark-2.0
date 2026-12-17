import AppKit
import SwiftUI
import Testing
@testable import SparkMac

@MainActor struct AcceptanceTests {
    func sample() throws -> LocalLibrary {
        let items = ["信息","播客","论文","会议"].flatMap { kind in
            (0..<130).map { i in
                Article(id:"\(kind)-\(i)",kind:kind,source:"\(kind)研究组\(i)",title:"\(kind)专题 \(i)",summary:"独立样例",sections:["证据编号 \(i)"])
            }
        }
        return LocalLibrary(location:try LibraryLocation(WorkflowTests().root()),articles:items,skipped:0)
    }

    @Test func navigation() async throws {
        let ws=Workspace(local:try sample())
        ws.go(.library)
        for kind in ["信息","播客","论文","会议"] {
            ws.libraryScope=kind
            let item=try #require(ws.categoryItems.last)
            let ids=try await ShelfPage.search(ws.categoryItems,"证据编号 129")
            #expect(ids == [item.id])
            ws.catalog.view.limit=144
            ws.catalog.scrollID=item.id
            ws.catalog.drill(kind=="会议" ? item.edition:item.source,workspace:ws)
            #expect(ws.catalog.accepts(item,workspace:ws))
            ws.open(item)
            ws.back()
            ws.back()
            #expect(ws.catalog.scrollID==item.id && ws.catalog.view.limit==144)
        }
        let a=try #require(ws.articles.first)
        ws.toggleFlag(a,star:true)
        ws.toggleFlag(a,star:false)
        for scope in ["全部","星标","稍后再读"] {
            ws.libraryScope=scope
            ws.shelfQuery=a.title
            let library=try #require(ws.local)
            let results=try await ws.libraryMatches(a.title,in:library)
            #expect(ws.filteredShelf(results).first?.id==a.id)
            ws.toggleMaterial(a)
            #expect(ws.selectedMaterials.first?.id==a.id)
            ws.toggleMaterial(a)
            if scope != "全部" {
                ws.toggleFlag(a,star:scope=="星标")
                #expect(ws.filteredShelf(results).isEmpty)
            }
        }
    }

    @Test func contrast() throws {
        let prefs=ReaderPreferences(defaults:nil)
        for dark in [false,true] {
            var env=EnvironmentValues()
            env.colorScheme=dark ? .dark:.light
            func luminance(_ color:Color) -> Double {
                let value=color.resolve(in:env)
                return 0.2126*Double(value.linearRed)+0.7152*Double(value.linearGreen)+0.0722*Double(value.linearBlue)
            }
            for green in [false,true] {
                prefs.green=green
                for (fg,bg,minimum) in [(Theme.ink,Theme.paper,4.5),(Theme.muted,Theme.sidebar,4.5),(prefs.accent,Theme.paper,4.5),(Theme.onControl,prefs.control,4.5),(prefs.signal,Theme.paper,3.0)] {
                    let a=luminance(fg), b=luminance(bg)
                    let ratio=(max(a,b)+0.05)/(min(a,b)+0.05)
                    #expect(ratio >= minimum)
                }
            }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_SNAPSHOT_DIR"] != nil))
    func matrix() async throws {
        _ = NSApplication.shared
        let dir=URL(fileURLWithPath:try #require(ProcessInfo.processInfo.environment["SPARK_SNAPSHOT_DIR"]))
        let library=try sample()
        for (width,green,dark) in [(1024,false,false),(1260,false,false),(1440,false,false),(1260,true,false),(1260,true,true),(1260,false,true)] {
            for space in [Space.today,.library,.review,.profile] {
                let ws=Workspace(local:library)
                ws.go(space)
                let prefs=ReaderPreferences(defaults:nil)
                prefs.green=green
                try await ShelfTests().capture(WorkspaceView(workspace:ws,session:LibrarySession(defaults:nil)).environment(prefs),CGSize(width:width,height:800),dir,(green || dark ? "主题\(green)\(dark)" : "验收")+"\(space)\(width)",dark:dark)
            }
        }
    }
}

extension AcceptanceTests {
    @Test func revisionsAndVolumeReplacement() async throws {
        let url=try WorkflowTests().root()
        let loc=try LibraryLocation(url)
        let path="Spark/信息/并发.md"
        try LibraryWriter.write(loc,path:path,text:"原文")
        try LibraryWriter.write(loc,path:path,text:"另一端",expected:"原文")
        #expect(throws:LibraryWriter.Conflict.self) {
            try LibraryWriter.write(loc,path:path,text:"此端",expected:"原文")
        }
        let copy=try LibraryWriter.saveConflict(loc,path:path,draft:"此端")
        #expect(try String(contentsOf:url.appendingPathComponent(path),encoding:.utf8)=="另一端")
        #expect(try String(contentsOf:url.appendingPathComponent(copy),encoding:.utf8)=="此端")
        let lib=try await LocalLibrary.load(LocalLibrary.scan(loc))
        var journal=ReadingJournal(loc,defaults:nil)
        let data=Data(#"{"docs":[{"path":"Spark/信息/并发.md","spots":{"doc":3}},{"path":"Spark/信息/并发.md","spots":{"doc":4}}]}"#.utf8)
        let result=try journal.restore(data,in:lib)
        #expect(result.matched==0 && result.skipped==2)
        let moved=url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        try FileManager.default.moveItem(at:url,to:moved)
        #expect(throws:(any Error).self) { try LibraryWriter.write(loc,path:path,text:"未挂载") }
        try FileManager.default.createDirectory(at:url,withIntermediateDirectories:false)
        #expect(throws:(any Error).self) { try LibraryWriter.write(loc,path:path,text:"替代盘") }
        #expect(!FileManager.default.fileExists(atPath:url.appendingPathComponent(path).path))
        let new=try LibraryLocation(moved)
        let again=try await LocalLibrary.load(LocalLibrary.scan(new))
        #expect(again.articles.count==2)
        try LibraryWriter.write(new,path:path,text:"明确重新选择",expected:"另一端")
        #expect(try LibraryWriter.latest(new,path:path)=="明确重新选择")
    }
}
