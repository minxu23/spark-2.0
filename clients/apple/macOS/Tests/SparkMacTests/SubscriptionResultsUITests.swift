import AppKit
import SwiftUI
import Testing
import Vision
@testable import SparkMac

@Suite(.serialized) @MainActor struct SubscriptionResultsUITests {
    @Test func awaitingRowsStayOutOfSelectionAndSavedResults() async throws {
        let library=try fixture()
        let workspace=Workspace(local:library)
        let jobs=try #require(workspace.jobs)
        let feed=Subscription(title:"隔离播客",kind:"播客",url:URL(string:"https://www.youtube.com/@example")!,format:"youtube")
        func episode(_ title:String,_ number:Int,_ status:FeedResult.Status)->FeedResult {
            FeedResult(.init(title:title),path:"Spark/\(number).md",video:"V000000000\(number)",status:status)
        }
        var awaiting=episode("往期待转写节目",1,.pending)
        awaiting.older=true
        awaiting.awaitingTranscription=true
        awaiting.error="尚无转写"
        var stale=episode("Archived transcript",2,.stored)
        stale.awaitingTranscription=true
        stale.needsSummary=true
        var backlog=episode("普通往期节目",3,.pending)
        backlog.older=true
        jobs.subscriptions=[feed]
        jobs.presentedFeeds=[feed.id]
        jobs.results[feed.id]=[awaiting,stale,backlog,episode("可选节目",4,.pending),episode("仅链接节目",5,.link),episode("收藏节目",6,.known)]

        let window=host(SubscriptionResults(workspace:workspace,jobs:jobs,onClose:{}))
        defer {window.close()}
        try await settle(window)
        #expect(hasText("1 个来源　·　1 期待选　·　2 期待转写　·　2 条已收录（含 1 期仅链接）",in:window))
        #expect(!hasText("选择失败节目",in:window))
        let all=try renderedText(in:window,area:.list)
        #expect(!contains("继续整理",in:all))
        #expect(contains(stale.title,in:all))
        let list=try scrollArea(.list,in:window)
        func clickRowControl(_ title:String)throws {
            let point=try #require(position(of:title,in:all),"列表文字 \(all.map(\.string))")
            // The leading control is centered beside the title and status lines.
            try click(CGPoint(x:list.minX+7,y:point.y+9),in:window)
        }
        try clickRowControl(awaiting.title)
        try await settle(window)
        #expect(hasText("已选 0 期",in:window))
        try clickRowControl("可选节目")
        try await settle(window)
        #expect(hasText("已选 1 期",in:window))
        try press("全选当前结果",in:window)
        try await settle(window)
        #expect(hasText("已选 3 期",in:window))

        try click("待转写",in:window,area:.tabs)
        try await settle(window)
        let waiting=try renderedText(in:window,area:.list)
        #expect(contains(awaiting.title,in:waiting))
        #expect(contains(stale.title,in:waiting),"待转写列表文字 \(waiting.map(\.string))")
        #expect(!contains("可选节目",in:waiting))
        #expect(!contains("打开",in:waiting))
        #expect(hasText("已选 3 期",in:window))
        #expect(hasText("筛选外 3",in:window))
        let selectAll=try requireButton("全选当前结果",in:window)
        let collect=try requireButton("输出计划",in:window)
        #expect(selectAll.isAccessibilityEnabled?() == false)
        #expect(collect.isAccessibilityEnabled?() == true)

        try click("往期",in:window,area:.tabs)
        try await settle(window)
        let older=try renderedText(in:window,area:.list)
        #expect(contains(backlog.title,in:older),"往期列表文字 \(older.map(\.string))")
        #expect(!contains(awaiting.title,in:older))
        try click("已收录",in:window,area:.tabs)
        try await settle(window)
        let saved=try renderedText(in:window,area:.list)
        #expect(contains("仅链接节目",in:saved))
        #expect(contains("收藏节目",in:saved))
        #expect(!contains(stale.title,in:saved))
    }

    @Test func feedLabelsFollowLatestOutcomeWithoutRepeatingGroupOrPath() async throws {
        let library=try fixture()
        let workspace=Workspace(local:library)
        let jobs=try #require(workspace.jobs)
        let feed=Subscription(title:"隔离订阅",kind:"信息",url:URL(string:"https://example.org/feed")!,legacyGroup:"单次分组",result:"新增 1 篇")
        let title="Reference article"
        jobs.subscriptions=[feed]
        jobs.results[feed.id]=[FeedResult(.init(title:title),path:"Spark/样稿.md",status:.stored)]

        let window=host(SubscriptionDesk(workspace:workspace,library:library,jobs:jobs,onClose:{}))
        defer {window.close()}
        try await settle(window)
        let sources=try renderedText(in:window,area:.list,includeZoom:false)
        #expect(sources.map{compact($0.string)}.joined(separator:"\n").components(separatedBy:"单次分组").count==2)
        #expect(contains("example.org",in:sources))
        try click("查看新增",in:window,area:.list)
        try await settle(window)
        let added=try renderedText(in:window,area:.list)
        #expect(contains("本次新增",in:added))
        #expect(!contains(feed.archiveFolder,in:added))
        #expect(!contains(feed.title,in:added))

        jobs.presentedFeeds=[]
        jobs.subscriptions[0].result="已是最新"
        try await settle(window)
        try click("最近收录",in:window,area:.list)
        try await settle(window)
        let recent=try renderedText(in:window,area:.list)
        #expect(contains("最近收录",in:recent))
        #expect(contains(title,in:recent),"最近收录列表文字 \(recent.map(\.string))")
        #expect(!contains("本次新增",in:recent))
    }

    private func fixture() throws -> LocalLibrary {
        LocalLibrary(location:try LibraryLocation(WorkflowTests().root()),articles:[],skipped:0)
    }

    private func host(_ content:some View)->NSWindow {
        _=NSApplication.shared
        let view=NSHostingView(rootView:content.environment(ReaderPreferences(defaults:nil))
            .transformEnvironment(\.accessibilityEnabled){$0=true}
            .environment(\.colorScheme,.light).frame(width:1000,height:760))
        let window=NSWindow(contentRect:NSRect(x:0,y:0,width:1000,height:760),styleMask:[.titled,.closable],backing:.buffered,defer:false)
        window.isReleasedWhenClosed=false
        window.contentView=view
        window.makeKeyAndOrderFront(nil)
        return window
    }

    private func settle(_ window:NSWindow) async throws {
        window.contentView?.layoutSubtreeIfNeeded()
        window.display()
        try await Task.sleep(for:.milliseconds(320))
        window.contentView?.layoutSubtreeIfNeeded()
    }

    private func nodes(in root:AnyObject)->[AnyObject] {
        var visited=Set<ObjectIdentifier>()
        var result=[AnyObject]()
        func walk(_ node:AnyObject) {
            guard visited.insert(ObjectIdentifier(node)).inserted else {return}
            result.append(node)
            for child in node.accessibilityChildren?() ?? [] {walk(child as AnyObject)}
            if node.accessibilityRole?() == .scrollArea,let object=node as? NSObject {
                for name in ["accessibilityVisibleChildren","accessibilityContents"] {
                    let selector=NSSelectorFromString(name)
                    guard object.responds(to:selector),
                          let children=object.perform(selector)?.takeUnretainedValue() as? [AnyObject] else {continue}
                    for child in children {walk(child)}
                }
            }
        }
        walk(root)
        return result
    }

    private func text(_ node:AnyObject)->[String] {
        let labels=[node.accessibilityLabel?()].compactMap{$0}.filter{!$0.isEmpty}
        guard let object=node as? NSObject else {return labels}
        // AppKit controls can expose their displayed title separately from their AX label.
        let titlesAndValues:[String] = ["accessibilityTitle","accessibilityValue"].compactMap { name in
            let selector=NSSelectorFromString(name)
            guard object.responds(to:selector),let value=object.perform(selector)?.takeUnretainedValue() else {return nil}
            return value as? String ?? (value as? NSAttributedString)?.string
        }
        return labels + titlesAndValues.filter{!$0.isEmpty}
    }

    private func hasText(_ title:String,in window:NSWindow)->Bool {
        nodes(in:window).contains{text($0).contains(title)}
    }

    private func isButton(_ node:AnyObject)->Bool {
        let role=node.accessibilityRole?()
        return role == .button || role == .link || role == .radioButton
    }

    private func buttonText(_ node:AnyObject)->[String] {
        nodes(in:node).flatMap(text)
    }

    private func requireButton(_ title:String,in window:NSWindow)throws -> AnyObject {
        let controls=nodes(in:window).filter(isButton)
        return try #require(controls.first{buttonText($0).contains(title)},
            "找不到按钮「\(title)」。当前按钮文本 \(controls.flatMap(buttonText))")
    }

    private func press(_ title:String,in window:NSWindow)throws {
        let control=try requireButton(title,in:window)
        #expect(control.accessibilityPerformPress?() == true)
    }

    private enum Area:Int {case tabs,list}

    private func scrollArea(_ area:Area,in window:NSWindow)throws -> CGRect {
        let view=try #require(window.contentView)
        let scrolls=nodes(in:window).compactMap{$0 as? NSScrollView}
        try #require(scrolls.count==2)
        let scroll=scrolls[area.rawValue]
        return scroll.convert(scroll.bounds,to:view)
    }

    // The test host exposes the Scroll Areas through AX, but omits their rendered
    // SwiftUI text and buttons. Read the scroll viewport without screen capture.
    private func renderedText(in window:NSWindow,area:Area,includeZoom:Bool=true)throws -> [RenderedLine] {
        let view=try #require(window.contentView)
        let rect=try scrollArea(area,in:window)
        let rep=try #require(view.bitmapImageRepForCachingDisplay(in:rect))
        view.cacheDisplay(in:rect,to:rep)
        let image=try #require(rep.cgImage)
        let request=VNRecognizeTextRequest()
        request.recognitionLanguages=["zh-Hans","en-US"]
        request.usesLanguageCorrection=false
        try VNImageRequestHandler(cgImage:image).perform([request])
        var lines=(request.results ?? []).compactMap { observation in
            observation.topCandidates(1).first.map{RenderedLine(text:$0,bounds:observation.boundingBox,viewport:rect,flipped:view.isFlipped)}
        }
        // Vision sometimes joins the leading checkbox to the title.
        if includeZoom && area == .list {
            let canvas=try #require(CGContext(data:nil,width:image.width*2,height:image.height*2,
                bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),
                bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
            canvas.interpolationQuality = .high
            canvas.draw(image,in:CGRect(x:0,y:0,width:canvas.width,height:canvas.height))
            let zoom=try #require(canvas.makeImage())
            let isolated=VNRecognizeTextRequest()
            isolated.recognitionLanguages=["zh-Hans","en-US"]
            isolated.usesLanguageCorrection=true
            isolated.regionOfInterest=CGRect(x:24/rect.width,y:0,width:1-24/rect.width,height:1)
            try VNImageRequestHandler(cgImage:zoom).perform([isolated])
            lines += (isolated.results ?? []).compactMap { observation in
                observation.topCandidates(1).first.map{RenderedLine(text:$0,bounds:observation.boundingBox,viewport:rect,flipped:view.isFlipped)}
            }
        }
        return lines
    }

    private struct RenderedLine {
        let text:VNRecognizedText
        let bounds:CGRect
        let viewport:CGRect
        let flipped:Bool
        var string:String {text.string}

        func position(of range:Range<String.Index>)->CGPoint {
            let box=(try? text.boundingBox(for:range))?.boundingBox ?? bounds
            return CGPoint(x:viewport.minX+box.midX*viewport.width,
                y:viewport.minY+(flipped ? 1-box.midY:box.midY)*viewport.height)
        }
    }

    private func compact(_ text:String)->String {String(text.filter{!$0.isWhitespace})}

    private func contains(_ title:String,in lines:[RenderedLine])->Bool {
        let expected=compact(title)
        return lines.contains{compact($0.string).localizedCaseInsensitiveContains(expected)}
    }

    private func position(of title:String,in lines:[RenderedLine])->CGPoint? {
        let pattern=title.map{NSRegularExpression.escapedPattern(for:String($0))}.joined(separator:"\\s*")
        for line in lines {
            if let range=line.string.range(of:pattern,options:.regularExpression) {return line.position(of:range)}
        }
        return nil
    }

    private func click(_ title:String,in window:NSWindow,area:Area)throws {
        let lines=try renderedText(in:window,area:area)
        let point=try #require(position(of:title,in:lines),"找不到「\(title)」。滚动区域文字 \(lines.map(\.string))")
        try click(point,in:window)
    }

    private func click(_ point:CGPoint,in window:NSWindow)throws {
        let view=try #require(window.contentView)
        let location=view.convert(point,to:nil)
        let now=ProcessInfo.processInfo.systemUptime
        let down=try #require(NSEvent.mouseEvent(with:.leftMouseDown,location:location,modifierFlags:[],timestamp:now,windowNumber:window.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1))
        let up=try #require(NSEvent.mouseEvent(with:.leftMouseUp,location:location,modifierFlags:[],timestamp:now,windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:0))
        window.sendEvent(down)
        window.sendEvent(up)
    }
}
