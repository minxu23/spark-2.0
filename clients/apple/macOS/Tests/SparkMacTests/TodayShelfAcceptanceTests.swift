import Foundation
import Testing
@testable import SparkMac

@MainActor
struct TodayShelfAcceptanceTests {
    private let now = Date(timeIntervalSince1970: 1_800_043_200)

    private func article(_ id: String, kind: String, date: Date, text: String = "合成正文", source: String = "合成资料") -> Article {
        Article(id: "local:" + id, kind: kind, source: source, title: id,
                summary: "合成摘要", sections: [text], modified: date)
    }

    @Test func briefHeadingJumpAndRereadKeepTheirReadState() throws {
        let loc = try LibraryLocation(WorkflowTests().root())
        var brief = article("本期简报", kind: "简报", date: now)
        brief.sections += ["## 合成主题", "### 核心发现", "### 冲突标题", "### 冲突标题", "### 来源"]
        brief.documents = [.init(path: "本期简报.md", markdown: brief.sections.joined(separator: "\n\n"))]
        let source = article("原始资料", kind: "信息", date: now)
        let library = LocalLibrary(location: loc, articles: [brief, source], skipped: 0)
        let workspace = Workspace(local: library, defaults: nil)
        workspace.go(.today)
        workspace.open(source)
        workspace.recordSpot(source, .init(part: 0, block: 0, percent: 25))
        workspace.back()

        #expect(brief.briefHeadings == ["合成主题", "核心发现", "来源"])
        workspace.openTodayBrief(brief, heading: "来源")
        #expect(workspace.pendingCitation?.text == "来源")
        workspace.recordSpot(brief, .init(part: 0, block: 4, percent: 100))
        workspace.open(source)
        workspace.back()
        #expect(workspace.selected?.id == brief.id)
        workspace.back()
        #expect(!TodayEdition(workspace, now: now).briefRead)

        workspace.markTodayBriefRead(brief)
        workspace.openTodayBrief(brief, fromStart: true)
        #expect(workspace.savedSpots[brief.id] == nil)
        workspace.recordSpot(brief, .init(part: 0, block: 0, percent: 10))
        workspace.back()
        workspace.restoreReading()

        let read = TodayEdition(workspace, now: now)
        #expect(read.brief?.id == brief.id)
        #expect(read.briefRead)
        #expect(read.resume?.id == source.id)
        #expect(read.days(excluding: []).isEmpty)
    }

    @Test func quietAndOldBriefUseRealDatesAndKeepDistinctIssues() throws {
        let loc = try LibraryLocation(WorkflowTests().root())
        let yesterday = try #require(Calendar.current.date(byAdding: .day, value: -1, to: now))
        var old = article("上期简报", kind: "简报", date: now)
        old.meta.published = yesterday
        let earlier = article("旧随手记", kind: "随手记", date: yesterday)
        let workspace = Workspace(local: LocalLibrary(location: loc, articles: [old, earlier], skipped: 0), defaults: nil)
        let quiet = TodayEdition(workspace, now: now)
        #expect(quiet.brief == nil)
        #expect(quiet.resume == nil)
        #expect(quiet.days(excluding: []).isEmpty)
        workspace.libraryScope = "简报"
        #expect(workspace.filteredShelf(workspace.articles).map(\.id) == [old.id])

        let current = article("本期简报", kind: "简报", date: now)
        workspace.reload(LocalLibrary(location: loc, articles: [current, old, earlier], skipped: 0))
        #expect(TodayEdition(workspace, now: now).brief?.id == current.id)
        #expect(workspace.filteredShelf(workspace.articles).map(\.id) == [current.id, old.id])
    }

    @Test func daysStandInOrderAndLeaveOutWhatIsShownAbove() throws {
        let loc = try LibraryLocation(WorkflowTests().root())
        func day(_ back: Int) -> Date { now.addingTimeInterval(-Double(back) * 86_400) }
        let articles = [article("前天", kind: "论文", date: day(2)), article("今天一", kind: "信息", date: now), article("昨天", kind: "剪藏", date: day(1)),
                        article("今天二", kind: "播客", date: now.addingTimeInterval(-60)), article("随手记", kind: "随手记", date: now), article("报告", kind: "报告", date: now)]
        let workspace = Workspace(local: LocalLibrary(location: loc, articles: articles, skipped: 0), defaults: nil)
        let edition = TodayEdition(workspace, now: now)
        let days = edition.days(excluding: ["local:今天二"])
        #expect(days.map { $0.articles.map(\.title) } == [["今天一"], ["昨天"], ["前天"]])
        #expect(Array(days.map(\.title).prefix(2)) == ["最新", "昨天"])
        #expect(Set(edition.days(excluding: []).flatMap { $0.articles.map(\.title) }) == ["今天一", "今天二", "昨天", "前天"])
    }

    @Test func picksStayUntilOthersAreAskedFor() throws {
        let loc = try LibraryLocation(WorkflowTests().root())
        var articles = (1...7).map { article("文章\($0)", kind: "信息", date: now.addingTimeInterval(-Double($0)), source: "来源\($0)") }
        articles.append(article("随手记", kind: "随手记", date: now))
        let workspace = Workspace(local: LocalLibrary(location: loc, articles: articles, skipped: 0), defaults: nil)
        workspace.pick()
        let first = workspace.picks.map(\.id)
        #expect(first.count == 3 && workspace.canPickOthers)
        #expect(!first.contains("local:随手记"))
        workspace.catalog.mark([articles[0]])
        workspace.pick()
        #expect(workspace.picks.map(\.id) == first)
        workspace.pick(others: true)
        #expect(workspace.picks.count == 3 && Set(workspace.picks.map(\.id)).isDisjoint(with: first))
        #expect(workspace.unreadByKind["信息"] == 6 && workspace.unreadByKind["随手记"] == nil)
    }

    @Test func categoriesRememberTheirDisplay() throws {
        let loc = try LibraryLocation(WorkflowTests().root())
        let defaults = try #require(UserDefaults(suiteName: testSuite("ShelfDisplay")))
        let library = LocalLibrary(location: loc, articles: [article("会议", kind: "会议", date: now)], skipped: 0)
        let workspace = Workspace(local: library, defaults: defaults)
        // Meetings and podcasts open on their covers, the other categories on the list.
        workspace.libraryScope = "播客"
        #expect(workspace.showsGroups)
        workspace.libraryScope = "论文"
        #expect(!workspace.showsGroups)
        workspace.catalog.group("论文", true)
        workspace.libraryScope = "会议"
        #expect(workspace.showsGroups)
        workspace.catalog.group("会议", false)
        #expect(!workspace.showsGroups)
        workspace.libraryScope = "全部"
        #expect(!workspace.showsGroups)
        let reopened = Workspace(local: library, defaults: defaults)
        reopened.libraryScope = "会议"
        #expect(!reopened.showsGroups)
        reopened.libraryScope = "播客"
        #expect(reopened.showsGroups)
        reopened.libraryScope = "论文"
        #expect(reopened.showsGroups)
        reopened.catalog.group("会议", true)
        reopened.libraryScope = "会议"
        #expect(reopened.showsGroups)
    }

    @Test func oldChineseAndISOBriefStampsAgree() throws {
        let yesterday = try #require(Calendar.current.date(byAdding: .day, value: -1, to: now))
        let chinese = article("旧期", kind: "简报", date: now, text: "生成时间：2026年10月3日 08:20。")
        let iso = article("信息简报 · 2026-10-03 08:20", kind: "简报", date: yesterday)
        let expected = try #require(Calendar.current.date(from: DateComponents(year: 2026, month: 10, day: 3, hour: 8, minute: 20)))
        #expect(chinese.briefDate == expected)
        #expect(iso.briefDate == expected)
    }

    /// The phone writes the time below the sources. Its brief stands before the excerpts of this Mac, also when those came later.
    @Test func theBriefOfThePhoneStandsOnTheFirstPage() throws {
        let calendar = Calendar.current, begin = calendar.startOfDay(for: now), noon = begin.addingTimeInterval(12 * 3600)
        func stamp(_ hour: Int) -> String {
            let day = calendar.dateComponents([.year, .month, .day], from: begin)
            return "生成时间：\(day.year!)年\(day.month!)月\(day.day!)日 \(String(format: "%02d", hour)):00"
        }
        let written = article("手机的", kind: "简报", date: now, text: String(repeating: "正文。", count: 400) + "\n\n## 出处\n\n1. 《甲》\n\n- \(stamp(9))（在手机上生成）\n- 看了 1 篇新内容", source: "今日简报")
        let excerpts = article("摘录", kind: "简报", date: now, text: stamp(10) + "。本期共 1 篇", source: "本机摘录")
        let library = LocalLibrary(location: try LibraryLocation(WorkflowTests().root()), articles: [excerpts, written], skipped: 0)
        #expect(written.briefDate == begin.addingTimeInterval(9 * 3600))
        #expect(TodayEdition(Workspace(local: library, defaults: nil), now: noon).brief?.id == written.id)
    }

    @Test func categorySearchAndStagedFiltersKeepTheSelection() async throws {
        #expect(Article.shelfTabs == ["全部", "随手记", "剪藏", "论文", "信息", "报告", "简报"])
        #expect(Article.sidebarShelves == ["会议", "播客"])
        let loc = try LibraryLocation(WorkflowTests().root())
        let conference = article("会议材料", kind: "会议", date: now, text: "合成电力数据")
        let clipping = article("收录材料", kind: "剪藏", date: now, text: "合成电力假设")
        let workspace = Workspace(local: LocalLibrary(location: loc, articles: [conference, clipping], skipped: 0), defaults: nil)
        workspace.shelfQuery = "电力"
        workspace.toggleMaterial(conference)
        workspace.selectSearchCategory("剪藏")
        let library = try #require(workspace.local)
        let matches = try await workspace.libraryMatches(workspace.shelfQuery, in: library)
        #expect(workspace.shelfQuery == "电力")
        #expect(Set(matches.map(\.id)) == Set([conference.id, clipping.id]))
        #expect(workspace.filteredShelf(matches).map(\.id) == [clipping.id])

        var draft = LibraryFilterSelection(workspace)
        draft.place = "本机"
        draft.ownership = "仅自己"
        #expect(workspace.place == "全部" && workspace.ownership == "全部")
        draft.apply(to: workspace)
        #expect(workspace.filteredShelf(matches).map(\.id) == [clipping.id])
        LibraryFilterSelection().apply(to: workspace)
        #expect(workspace.place == "全部" && workspace.ownership == "全部")
        #expect(workspace.shelfQuery == "电力" && workspace.libraryScope == "剪藏")
        #expect(workspace.selection == Set([conference.id]))
    }
}
