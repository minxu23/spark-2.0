import Foundation
import SparkCore
import SwiftUI
import Testing
@testable import SparkMac

@MainActor @Suite(.serialized)
struct PlacePagesTests {
    @Test func aJudgementOpensInItsProjectAndBackLeadsThere() {
        let workspace = Workspace(quietDay: false)
        workspace.open(project: ProjectsPage.route, fresh: true)
        workspace.open(project: "p1")
        workspace.open(project: "p1", thesis: "t1")
        workspace.open(project: "p1", thesis: "t1")
        #expect(workspace.route.thesis == "t1")
        workspace.back()
        #expect(workspace.route.project == "p1" && workspace.route.thesis == nil)
        workspace.back()
        #expect(workspace.route.project == ProjectsPage.route && !workspace.canGoBack)
    }

    @Test func aSourceOpensItsArticlesAndBackLeadsToTheList() throws {
        let folder = try WorkflowTests().root()
        let articles = [Article(id: "a", kind: "剪藏", source: "来源甲", title: "一", summary: "", sections: []),
                        Article(id: "b", kind: "论文", source: "来源乙", title: "二", summary: "", sections: [])]
        let workspace = Workspace(local: LocalLibrary(location: try LibraryLocation(folder), articles: articles, skipped: 0), defaults: nil)
        workspace.open(project: SourcesPage.route, fresh: true)
        workspace.open(source: "来源乙")
        #expect(workspace.scopedFolder == "来源乙" && workspace.route.project == nil)
        #expect(workspace.filteredShelf(workspace.articles).map(\.id) == ["b"])
        workspace.back()
        #expect(workspace.route.project == SourcesPage.route)
    }

    @Test func pausingASourceKeepsItsSettings() throws {
        let folder = try WorkflowTests().root()
        let workspace = Workspace(local: LocalLibrary(location: try LibraryLocation(folder), articles: [], skipped: 0), defaults: nil)
        let jobs = try #require(workspace.jobs)
        var feed = Subscription(title: "来源甲", kind: "播客", url: try #require(URL(string: "https://www.youtube.com/@example")))
        (feed.automatic, feed.interval, feed.captionsSince) = (true, 360, Date())
        jobs.subscriptions = [feed]
        jobs.setAutomatic(feed, false)
        #expect(jobs.subscriptions.map(\.automatic) == [false] && jobs.subscriptions[0].minutes == 0)
        let paused = Date()
        jobs.setAutomatic(jobs.subscriptions[0], true)
        #expect(jobs.subscriptions[0].minutes == 360)
        // Captions count from the moment it is switched on again.
        #expect(try #require(jobs.subscriptions[0].captionsSince) >= paused)
        #expect(workspace.subscription(of: "来源甲")?.id == feed.id)
        // Two of the same name can't be told apart.
        jobs.subscriptions.append(Subscription(title: "来源甲", kind: "信息", url: try #require(URL(string: "https://example.com/feed"))))
        #expect(workspace.subscription(of: "来源甲") == nil)
    }

    @Test func aReviewKeepsItsWordsWhenTheRecordChangedElsewhere() {
        func thesis(_ rev: Int, _ status: String) -> InvestmentRecord {
            InvestmentRecord(type: "thesis", id: "t1", rev: rev, at: rev, author: "local", seq: rev,
                             data: ["statement": "毛利率会回升", "status": .text(status), "owner": "local", "signal": "s1"])
        }
        var review = ThesisReview(thesis(1, "pending"))
        #expect(!review.isTouched)
        (review.status, review.reason, review.next) = ("supported", " 财报已证实 ", "2027-01-10")
        #expect(review.isTouched)
        let moved = review.moved(to: thesis(2, "partial"))
        #expect(moved.change.base == 2)
        #expect(moved.change.data?.text("status") == "supported" && moved.change.data?.text("reason") == "财报已证实")
        #expect(moved.change.data?.text("nextReview") == "2027-01-10" && moved.change.data?.text("statement") == "毛利率会回升")
    }
}
