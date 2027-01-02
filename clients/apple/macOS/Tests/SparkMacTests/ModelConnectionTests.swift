import AppKit
import Foundation
import SwiftUI
import Testing
@testable import SparkMac

struct ModelConnectionTests {
    @Test func diagnostics() async throws {
        for provider in [ModelService.router,.claude] {
            let model = provider == .router ? "google/gemini-3.8-flash" : "sample"
            let limit = provider == .router ? 512 : 32
            let cases = [
                (podcast: false, prompt: "Reply with only OK.", reply: "OK"),
                (podcast: true, prompt: "Return only JSON with key translation containing the Chinese translation of: Blue sky.",
                 reply: #"{"translation":"蓝天"}"#)
            ]
            for sample in cases {
                let target = ModelConnection(provider:provider,model:model,podcast:sample.podcast)
                var sends = 0
                try await target.test(send:{ req in
                    sends += 1
                    let body = try #require(req.httpBody)
                    let payload = try #require(try JSONSerialization.jsonObject(with:body) as? [String:Any])
                    #expect(req.httpMethod == "POST")
                    #expect(payload["model"] as? String == model)
                    #expect(payload["max_tokens"] as? Int == limit)
                    let messages = try #require(payload["messages"] as? [[String:String]])
                    #expect(messages == [["role":"user","content":sample.prompt]])
                    let response: [String: Any] = provider == .router
                        ? ["choices": [["message": ["content": sample.reply]]]]
                        : ["content": [["text": sample.reply]]]
                    return (try JSONSerialization.data(withJSONObject:response),200)
                },credentials:{_ in "fixture"})
                #expect(sends == 1)
            }
            let check = ModelConnection(provider:provider,model:model)
            for status in [400,401,402,403,404,429,500] {
                do {
                    try await check.test(send:{ _ in (Data("server body".utf8),status) }, credentials:{_ in "fixture"})
                    Issue.record("不应通过")
                } catch {
                    #expect(error.localizedDescription.contains(String(status)))
                    #expect(!error.localizedDescription.contains("server body"))
                }
            }
            let episode = ModelConnection(provider:provider,model:model,podcast:true)
            await #expect(throws:LibraryWriter.Failure.self) {
                try await episode.test(send:{_ in (Data("{}".utf8),200)},credentials:{_ in "fixture"})
            }
        }
    }

    @Test @MainActor func choicesAndConsent() async throws {
        let location = try LibraryLocation(WorkflowTests().root())
        let prefs = try #require(UserDefaults(suiteName:testSuite("connection."+UUID().uuidString)))
        let lib = try await LocalLibrary.load(LocalLibrary.scan(location))
        let ws = Workspace(local:lib,defaults:prefs)
        let jobs = try #require(ws.jobs)
        jobs.provider = .router
        jobs.model = "sample/review"
        #expect(jobs.episodeTarget.model == "sample/review")
        jobs.episodeProvider = .claude
        jobs.episodeCloudModels["Anthropic"]="episode"
        let snapshot = jobs.episodeTarget
        #expect(snapshot.model == "episode" && snapshot.provider == .claude)
        let reopened = LibraryJobs(location,defaults:prefs)
        #expect(reopened.episodeTarget == snapshot)
        let feed = Subscription(title:"Test",kind:"播客",url:URL(string:"https://www.youtube.com/@fixture")!,format:"youtube")
        let entry = FeedParser.Entry(title:"one",link:"https://youtu.be/V0000000000",key:"yt:video:V0000000000")
        jobs.subscriptions=[feed]
        jobs.presentedFeeds=[feed.id]
        jobs.results[feed.id]=try VideoRefresh(feed:feed,entries:[entry],previous:[],library:lib,index:EpisodeIndex(lib)).rows
        let row = try #require(jobs.results[feed.id]?.first)
        jobs.collect([row.id],mode:.subtitles,workspace:ws)
        #expect(!jobs.busy && jobs.task == nil)
        jobs.episodeProvider=nil
        jobs.collect([row.id],mode:.subtitles,workspace:ws,approval:snapshot)
        #expect(!jobs.busy && jobs.task == nil)
        #expect(jobs.episodeTarget.model == "sample/review")
        #expect(LibraryJobs(location,defaults:prefs).episodeProvider == nil)
        jobs.provider = .local
        jobs.model = "review-local"
        jobs.episodeProvider = .local
        jobs.summaryModel = "episode-local"
        #expect(jobs.episodeTarget.model == "episode-local")
        jobs.episodeProvider = nil
        #expect(jobs.episodeTarget.model == "review-local")
    }

    @Test(.enabled(if:ProcessInfo.processInfo.environment["SPARK_MODEL_SNAPSHOT"] != nil))
    @MainActor func modelWindow() async throws {
        _ = NSApplication.shared
        let folder = URL(fileURLWithPath:try #require(ProcessInfo.processInfo.environment["SPARK_MODEL_SNAPSHOT"]))
        let jobs = LibraryJobs(try LibraryLocation(WorkflowTests().root()),defaults:nil)
        jobs.provider = .router
        jobs.model = "example/chat"
        jobs.planner = "example/plan"
        jobs.episodeProvider = .claude
        jobs.episodeCloudModels["Anthropic"]="example-episode"
        let panel = Form {ModelPanel(jobs:jobs)}.formStyle(.grouped)
        try await ShelfTests().capture(panel,CGSize(width:520,height:570),folder,"模型设置")
        jobs.episodeProvider = nil
        try await ShelfTests().capture(panel,CGSize(width:720,height:500),folder,"沿用模型")
    }

    @Test(.enabled(if:ProcessInfo.processInfo.environment["SPARK_CAPTION_LOCAL_MODEL"] != nil))
    func localCheck() async throws {
        let model = try #require(ProcessInfo.processInfo.environment["SPARK_CAPTION_LOCAL_MODEL"])
        try await ModelConnection(provider:.local,model:model,podcast:true).test()
    }
}

extension ModelConnectionTests {
    @Test func aManuscriptIsAskedWithoutThinking() throws {
        let connection = ModelConnection(provider:.router,model:"anthropic/claude-haiku-5.5",podcast:true)
        func body(quiet:Bool) throws -> [String:Any] {
            let request = try connection.manuscriptRequest("p",token:"t",maxTokens:8000,timeout:60,quiet:quiet)
            return try #require(JSONSerialization.jsonObject(with:request.httpBody ?? Data()) as? [String:Any])
        }
        #expect((try body(quiet:true)["reasoning"] as? [String:String]) == ["effort":"none"])
        #expect(try body(quiet:false)["reasoning"] == nil)
    }

    @Test func privateEditsStayLocal() async throws {
        let location = try LibraryLocation(WorkflowTests().root())
        let library = try await LocalLibrary.load(LocalLibrary.scan(location))
        let feed = Subscription(title:"Test",kind:"播客",url:URL(string:"https://www.youtube.com/@fixture")!,format:"youtube")
        let entry = FeedParser.Entry(title:"one",link:"https://youtu.be/V0000000001",key:"yt:video:V0000000001")
        let row = try #require(try VideoRefresh(feed:feed,entries:[entry],previous:[],library:library,index:EpisodeIndex(library)).rows.first)
        try await EpisodeWriter.save(row,feed:feed,library:library,mode:.subtitles,subtitles:{_ in "A simple public sentence. >> Another turn."})
        let text = try LibraryWriter.latest(location,path:row.path)
        try EpisodeDraft(text).requireUnchangedTranscript()
        let modified = text + "\nMy own notes.\n"
        #expect(throws:LibraryWriter.Failure.self) { try EpisodeDraft(modified).requireUnchangedTranscript() }
        let legacy = text.split(separator:"\n",omittingEmptySubsequences:false)
            .filter{!$0.hasPrefix("spark_transcript_sha256:")}.joined(separator:"\n")
        #expect(throws:LibraryWriter.Failure.self) { try EpisodeDraft(legacy).requireUnchangedTranscript() }
    }
}
