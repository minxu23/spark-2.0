import Testing
import Foundation
@testable import SparkMac

struct EpisodeCompletionTests {
    private let path = "Spark/播客/test.md"
    private let linkOnly = "---\nkind: \"播客\"\nspark_rss_link: true\nspark_subscription_key: abc\n---\n\n# Test\n\nShow notes.\n\n[原文](<https://example.org/e>)\n\n[媒体](<https://example.org/a.mp3>)\n"

    private func library(_ text:String) async throws -> (LibraryLocation,LocalLibrary) {
        let location = try LibraryLocation(WorkflowTests().root())
        try LibraryWriter.write(location,path:path,text:text)
        return (location,try await LocalLibrary.load(LocalLibrary.scan(location)))
    }

    @Test func linkOnlyEpisodeOffersTranscription() async throws {
        let (_,loaded) = try await library(linkOnly)
        let article = try #require(loaded.articles.first)
        let item = try #require(EpisodeCompletion(article))
        #expect(item.step == .transcribe(URL(string:"https://example.org/a.mp3")))
        #expect(!EpisodeAudio.allows(try #require(URL(string:"https://127.0.0.1/a.mp3"))))
        #expect(!EpisodeAudio.allows(try #require(URL(string:"http://example.org/a.mp3"))))
    }

    @MainActor @Test func transcriptIsKeptWhenOrganizingFailsAndCanBeFinished() async throws {
        let (location,loaded) = try await library(linkOnly)
        let workspace = Workspace(local:loaded,defaults:nil)
        let jobs = try #require(workspace.jobs)
        jobs.translationRoot = try WorkflowTests().root()
        jobs.episodeProvider = .local
        let article = try #require(loaded.articles.first)
        jobs.complete(article,workspace:workspace,
                      download:{ _,folder in folder.appendingPathComponent("episode.mp3") },
                      recognize:{ _ in .init(text:"Chips are supplied.",raw:"Chips are supplied.") },
                      podcastPrompt:{ _,_ in throw URLError(.cannotConnectToHost) })
        await jobs.task?.value
        let pending = try LibraryWriter.latest(location,path:path)
        #expect(EpisodeWriter.pendingSummary(pending) && !pending.contains("spark_rss_link"))
        #expect(pending.contains("Show notes.") && pending.contains("## 整理稿\n\nChips are supplied."))
        #expect(jobs.importSummary.hasPrefix("转写稿已保存"))

        let reopened = try #require(workspace.local?.articles.first)
        #expect(EpisodeCompletion(reopened)?.step == .organize)
        jobs.complete(reopened,workspace:workspace,
                      download:{ _,_ in Issue.record("已有转写稿，不应再下载"); throw CancellationError() },
                      podcastPrompt:PodcastEditionTests.mock)
        await jobs.task?.value
        let done = try LibraryWriter.latest(location,path:path)
        #expect(done.contains("spark_summary: complete") && done.contains("> 译文 Chips are supplied."))
        #expect(EpisodeCompletion(try #require(workspace.local?.articles.first)) == nil)
    }
}

extension EpisodeCompletionTests {
    @MainActor @Test func writtenPostInPodcastFeedIsTranslatedAsAnArticle() async throws {
        let text = linkOnly.replacingOccurrences(of:"a.mp3",with:"cover.avif")
            .replacingOccurrences(of:"Show notes.",with:String(repeating:"Chips are supplied to many customers every year. ",count:6))
        let (_,loaded) = try await library(text)
        let article = try #require(loaded.articles.first)
        #expect(article.isTextPost)
        #expect(EpisodeCompletion(article) == nil)
        let workspace = Workspace(local:loaded,defaults:nil)
        #expect(EpisodeSupplementMenu().actions(for:article,in:workspace).contains(.translate))
    }
}
