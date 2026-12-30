import SwiftUI
import AppKit
import Foundation
import SparkCore
import Testing
@testable import SparkMac

@MainActor struct ResearchFlowTests {
    @Test func chapterRequestsAreCompleteAndHaveRoomForLongGenerations() throws {
        for service in [ModelService.router,.claude] {
            let target = ModelConnection(provider:service,model:"sample")
            let original = String(repeating:"文",count:23999)+"尾"
            let request = try target.researchRequest("核对全文",context:original,output:16384,token:"test")
            #expect(request.timeoutInterval == 480)
            let data = try #require(request.httpBody)
            let body = try #require(JSONSerialization.jsonObject(with:data) as? [String:Any])
            #expect(body["max_tokens"] as? Int == 16384)
            let messages = try #require(body["messages"] as? [[String:String]])
            #expect(messages.first?["content"]?.hasSuffix(original) == true)
            #expect(throws:ResearchFailure.self) {
                try target.researchRequest("核对",context:original+original,output:8192,token:"test")
            }
        }
    }

    @Test func topicCanOpenQuestionWithoutOverlappingClaims() throws {
        let inputs = ResearchArchive.Inputs(ids:[],references:[],chapters:2,separate:false,parent:nil,tracking:true)
        var topic = ResearchArchive(question:"RSI",markdown:"原文",claims:[],baseline:[],inputs:inputs)
        #expect(topic.relatedTopic("RSI 限速"))
        let article = "试点等待两周。"
        let raw = #"{"branch":{"question":"审批影响下一轮吗？","reason":"引入等待期","quote":"试点等待两周。","test":"对比有无等待期的工期"}}"#
        try topic.recordDiscovery(raw,passage:article,key:"1",title:"限速",model:"test")
        #expect(topic.reviews.first?.branch?.question == "审批影响下一轮吗？")
        #expect(throws:ResearchFailure.self) { try topic.recordDiscovery(raw,passage:article,key:"2",title:"重复",model:"test") }
        let project = ResearchArchive(question:"RSI",markdown:"原文",claims:[],baseline:[])
        #expect(throws:ResearchFailure.self) { try project.calibration([],passage:article) }
    }

    @Test func fromSelectionToNewEdition() async throws {
        let root = try WorkflowTests().root()
        defer { try? FileManager.default.removeItem(at:root) }
        let location = try LibraryLocation(root)
        let folder = root.appendingPathComponent("temporary-archive")
        try LibraryWriter.write(location,path:"Spark/验收.md",text:"# 设备验收\n\n设备已齐，等待许可。\n\n周五许可生效。")
        func workspace() async throws -> Workspace {
            let library = try await LocalLibrary.load(LocalLibrary.scan(location))
            let ws = Workspace(local:library,defaults:UserDefaults(suiteName:testSuite(UUID().uuidString)))
            let jobs = try #require(ws.jobs)
            for (role,model) in [(ModelRole.answer,"e"),(.planner,"r"),(.report,"w"),(.quality,"c")] {
                jobs.setProvider(.router,for:role)
                jobs.setModel(model,for:role)
            }
            return ws
        }
        let ws = try await workspace()
        let jobs = try #require(ws.jobs)
        let ids = await LocalTasks.evidence("设备验收",items:ws.articles).map(\.id)
        try #require(ids.count == 1)
        let scope = try #require(DeepReportScope.capture(ws,jobs:jobs,question:"验收",ids:ids,separateReviewer:true,chapterLimit:2,archive:true,tracking:true))
        var roles = Set<String>()
        var reads = 0
        func session(_ input:DeepReportScope) -> DeepReportSession {
            DeepReportSession(input,storage:{ _ in folder },send:{ target,step in
                #expect(step.prompt.contains("持续研究主题"))
                roles.insert(target.model)
                if step.stage == .read { reads += 1 }
                return try ResearchDeliveryTests.answer(target.model,step)
            })
        }
        do {
            _ = try await session(scope).generate(workspace:ws,jobs:jobs,limit:1,progress:{ _ in })
            Issue.record("Should pause at the approved budget")
        } catch { #expect(error.localizedDescription.contains("上限")) }
        #expect(try ResearchArchive.load(in:folder).isEmpty)
        if let path = ProcessInfo.processInfo.environment["SPARK_RESEARCH_SNAPSHOT_DIR"] {
            _ = NSApplication.shared
            ws.selection = Set(ids)
            try await ShelfTests().capture(DeepReportSheet(workspace:ws,jobs:jobs,question:"设备验收") { _,_ in }.background(Color(nsColor:.windowBackgroundColor)),
                CGSize(width:640,height:710),URL(fileURLWithPath:path),"研究选材")
            ws.selection = []
        }
        let report = try await session(scope).generate(workspace:ws,jobs:jobs,limit:40,progress:{ _ in })
        #expect(reads == 1)
        #expect(roles == ["r","w","c","e"])
        #expect(jobs.review.lastDelivery == report)
        let pages = ResearchPages(report:report,notebook:jobs.review.lastNotebook)
        #expect(pages.order == ["摘要","洞见","全文","资料","底稿"])
        #expect(pages.sources["2"]?.contains("周五许可生效") == true)
        #expect(pages.pages["全文"]?.contains("周五取得许可") == true)
        if let path = ProcessInfo.processInfo.environment["SPARK_RESEARCH_SNAPSHOT_DIR"] {
            try await ShelfTests().capture(ResearchReading(report:report,notebook:jobs.review.lastNotebook).background(Color(nsColor:.windowBackgroundColor)),
                CGSize(width:760,height:640),URL(fileURLWithPath:path),"阅读报告")
        }
        var old = try #require(ResearchArchive.load(in:folder).first)
        #expect(old.inputs?.ids == ids)
        let extra = "验收许可改为周六生效。"
        try LibraryWriter.write(location,path:"Spark/变更.md",text:"# 验收许可变更\n\n"+extra)
        let next = try await workspace()
        let library = try #require(next.local)
        let article = try #require(next.articles.first { !ids.contains($0.id) })
        let fingerprint = ResearchArchive.fingerprint(article.id,article.sections)
        let matches = old.matches(extra)
        try #require(!matches.isEmpty)
        let changes = matches.map { ["claim":$0.id,"effect":"weakens","quote":extra,"reason":"日期改变","proposed":"重新核对生效日"] }
        let branch = ["question":"许可延期如何影响后续排班？","reason":"需要考虑排班冲突","quote":extra,"test":"比较有无备用班次的交付日期"]
        let raw = String(decoding:try JSONEncoder().encode(changes),as:UTF8.self)
        let discovery = String(decoding:try JSONSerialization.data(withJSONObject:["branch":branch]),as:UTF8.self)
        #expect(throws:ResearchFailure.self) {
            try old.record(raw,selected:matches,passage:"与引句无关",key:fingerprint,title:article.title,model:"w")
        }
        #expect(old.reviews.isEmpty)
        try old.record(raw,selected:matches,passage:extra,key:fingerprint,title:article.title,model:"w")
        try old.save(in:folder)
        let baseline = try #require(old.reviews.first)
        #expect(throws:ResearchFailure.self) {
            try old.recordDiscovery(discovery,passage:"无法核实",key:fingerprint,title:article.title,model:"e")
        }
        old = try #require(ResearchArchive.load(in:folder).first)
        try old.recordDiscovery(discovery,passage:extra,key:fingerprint,title:article.title,model:"e")
        let review = try #require(old.reviews.first)
        #expect(old.reviews.count == 1 && review.id == baseline.id)
        #expect(review.changes.map(\.effect) == baseline.changes.map(\.effect))
        #expect(review.model == "w" && review.discoveryModel == "e")
        try old.dismissBranch(review.id,dismissed:true)
        try old.save(in:folder)
        #expect(try ResearchArchive.load(in:folder).first?.reviews.first?.dismissed == true)
        try old.dismissBranch(review.id,dismissed:false)
        try old.save(in:folder)
        let revision = ResearchRevision(old,library:library,branch:review)
        #expect(revision.question.contains("备用班次"))
        #expect(revision.branchReview == review.id)
        #expect(ResearchRevision(old,library:library).question == old.question)
        #expect(revision.ids == Set(ids+[article.id]))
        #expect(revision.missing == 0)
        #expect(revision.tracking)
        let nextJobs = try #require(next.jobs)
        let scope2 = try #require(DeepReportScope.capture(next,jobs:nextJobs,question:revision.question,ids:ids+[article.id],
            separateReviewer:revision.separate,chapterLimit:revision.chapterLimit,archive:true,tracking:revision.tracking,branchReview:revision.branchReview,parent:revision.parent))
        _ = try await session(scope2).generate(workspace:next,jobs:nextJobs,limit:40,progress:{ _ in })
        let saved = try ResearchArchive.load(in:folder)
        #expect(saved.count == 2)
        #expect(saved.first?.inputs?.parent == old.id)
        #expect(saved.first?.inputs?.branchReview == review.id)
        #expect(saved.first?.unseen(fingerprint) == false)
        #expect(saved.last?.markdown == report)
        #expect(saved.last?.reviews.count == 1)
        nextJobs.setModel("different",for:.report)
        #expect(throws:ResearchFailure.self) { try scope2.validate(next,jobs:nextJobs) }
    }
}
