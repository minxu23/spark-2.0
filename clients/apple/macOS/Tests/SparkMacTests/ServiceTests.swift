import Testing
import Foundation
import SparkIngestion
@testable import SparkMac

struct ServiceTests {
    @MainActor @Test func lease() throws {
        let one = try LibraryLocation(WorkflowTests().root())
        let two = try LibraryLocation(WorkflowTests().root())
        let jobs = LibraryJobs(one, defaults:nil)
        #expect(jobs.service.permits(one))
        #expect(!jobs.service.permits(two))
        jobs.stopService()
        #expect(!jobs.service.permits(one))
    }

    @Test func speakerLabels() throws {
        let dir = try WorkflowTests().root()
        let vtt = "WEBVTT\n\n00:00.000 --> 00:01.000\n<v Alice>Hello.</v>\n\n00:01.000 --> 00:02.000\n<v.t Bob>Goodbye.</v>\n"
        try vtt.write(to:dir.appendingPathComponent("video.en.vtt"),atomically:true,encoding:.utf8)
        let notes = EpisodeNotes(try OfflineCapture.readCaptions(in:dir))
        #expect(notes.paragraphs == ["Alice: Hello.", "Bob: Goodbye."])
    }

    @Test func translationCoverage() async throws {
        let notes = EpisodeNotes(String(repeating:"Alice: One important thing. >> Bob: Another. ",count:90))
        let turns = try await notes.translated { "译文 " + $0 }
        #expect(turns.count > 1)
        var count = 0
        let resumed = try await notes.translated(resume: Array(turns.dropLast())) { count += 1; return "译文 " + $0 }
        #expect(count == 1)
        #expect(resumed.map(\.translation) == turns.map(\.translation))
        #expect(turns.map(\.original).joined(separator:"\n") == notes.paragraphs.joined(separator:"\n"))
        #expect(turns.allSatisfy{$0.translation == "译文 " + $0.original})
    }

    @Test func retryAfterReopen() async throws {
        let location = try LibraryLocation(WorkflowTests().root())
        let initial = try await LocalLibrary.load(LocalLibrary.scan(location))
        let feed = Subscription(title:"Podcast",kind:"播客",url:URL(string:"https://www.youtube.com/@sample")!,format:"youtube")
        let item = FeedParser.Entry(title:"A",link:"https://www.youtube.com/watch?v=T0000000003",key:"yt:video:T0000000003")
        func first(_ library:LocalLibrary) throws -> FeedResult {
            try VideoRefresh(feed:feed,entries:[item],previous:[],library:library,index:EpisodeIndex(library)).rows[0]
        }
        let row = try first(initial)
        try await EpisodeWriter.save(row,feed:feed,library:initial,mode:.subtitles,subtitles:{_ in "A long enough text about subtitle processing."})
        let reopened = try await LocalLibrary.load(LocalLibrary.scan(location))
        #expect(try first(reopened).needsSummary == true)
        let original = try LibraryWriter.latest(location,path:row.path)
        try await EpisodeWriter.completeSummary(library:reopened,path:row.path,original:original,model:"fixture",podcastPrompt:PodcastEditionTests.mock)
        #expect(try LibraryWriter.latest(location,path:row.path).contains("spark_summary: complete"))
        await #expect(throws:(any Error).self) {
            try await EpisodeWriter.completeSummary(library:reopened,path:row.path,original:original,model:"fixture",podcastPrompt:PodcastEditionTests.mock)
        }
    }
}
