import Foundation
import Testing
@testable import SparkMac

@Suite(.serialized)
@MainActor
struct ChapterBackfillTests {
    private let title = "城市交通数据的采集流程及分析方法"
    private let shortTitle = "城市交通数据采集分析"
    private let existingTitle = "山区气象观测站的建设流程及选址标准"
    private let existingShortTitle = "山区气象观测站选址"
    private let otherTitle = "港口物流调度系统的部署流程及评估方法"
    private let otherShortTitle = "港口物流调度系统部署"
    private let boundary = "一二三四五六七八九十甲乙丙丁"
    private let outsideTitle = "这行长标题属于附录并且不能进入回填计划"
    private let mainPath = "Spark/播客/合成单集.md"
    private let otherPath = "Spark/播客/另一合成单集.md"
    private let bodyMarker = "SYNTHETIC_BODY_ONLY"

    @Test func plansOnlyIncludeUnlabeledLongHeadingsInChapterSectionWithYAML() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }

        try fixture.write(document(), at: mainPath)
        try fixture.write(document(heading: otherTitle, timestamped: false), at: otherPath)
        try fixture.write("# 无 YAML\n\n### 分段\n\n#### \(title)\n", at: "Spark/播客/无 YAML.md")
        try fixture.write(document(heading: boundary), at: "Spark/播客/十四字.md")

        let library = try await fixture.load()
        let plans = ChapterBackfill.plans(library)
        #expect(library.articles.filter { $0.kind == "播客" }.count == 4)
        #expect(boundary.count == 14)
        #expect(plans.count == 2)
        #expect(Set(plans.map(\.titles)) == Set([[title], [otherTitle]]))
    }

    @Test func fallbackIsIndependentAndPreservesNamesAndRisk() throws {
        let title = "宏观：加息、信用利差与衰退风险"
        let response = #"{"revisions":[{"id":0,"shortTitle":"加息、信用利差与衰退","anchors":["加息","利差"]}],"alternatives":[{"id":0,"shortTitle":"加息、信用利差与衰退风险","anchors":["加息","利差","风险"]}]}"#
        let labels = try ChapterBackfill.choices(response,titles:[title])
        #expect(labels[0]?.map(\.short) == ["加息、信用利差与衰退风险"])
        let role = ChapterLabel.select(title:"构建者与非构建者；PowerPoint与CRM的教训",anchors:["构建者","PPT"],candidates:["构建者与非构建者；PPT与CRM教训"])
        #expect(role?.short == "谁是构建者？看PPT与CRM")
        let swapped = response.replacingOccurrences(of:"风险",with:"2028风险")
        #expect(try ChapterBackfill.choices(swapped,titles:[title]).isEmpty)
        let duplicate = #"{"revisions":[{"id":0,"shortTitle":"加息、信用利差与衰退风险","anchors":["加息","利差"]},{"id":0,"shortTitle":"加息、信用利差与衰退风险","anchors":["加息","利差"]}]}"#
        #expect(try ChapterBackfill.choices(duplicate,titles:[title]).isEmpty)
    }

    @Test func independentCandidatesAndMeaning() throws {
        let response = #"{"revisions":[{"id":0,"shortTitle":"平台营收为何增长","anchors":["平台","营收"]}],"alternatives":[{}]}"#
        let accepted = try ChapterBackfill.choices(response,titles:["这家平台营收持续增长的主要原因"])
        #expect(accepted[0]?.first?.short == "平台营收为何增长")
        #expect(ChapterLabel.select(title:"专家推测苹果收购芯片公司",anchors:["苹果","芯片公司"],candidates:["苹果收购芯片公司"]) == nil)
        #expect(ChapterLabel.select(title:"人工智能产业发展及就业影响",anchors:["人工智能","智能"],candidates:["人工智能产业发展"]) == nil)
    }

    @Test func bareTimestampAndAmbiguousNewlines() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let bare = document().replacingOccurrences(of:"(https://example.com)",with:"")
        try fixture.write(bare, at:mainPath)
        try fixture.write("---\r\n" + bare.dropFirst(4), at:otherPath)
        let library = try await fixture.load()
        let plans = ChapterBackfill.plans(library)
        #expect(plans.map(\.path) == [mainPath])
        #expect(plans.first?.titles == [title])
    }

    @Test(arguments: [true, false])
    func writesOnlyLabelsAndASecondScanNeedsNoPrompt(timestamped: Bool) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let original = document(timestamped: timestamped)
        try fixture.write(original, at: mainPath)
        let (ws, jobs) = try await fixture.workspace()
        let plans = ChapterBackfill.plans(try #require(ws.local))
        #expect(plans.map(\.titles) == [[title]])
        let reply = response(shortTitle, anchors: ["城市交通", "数据", "采集", "分析"])

        var requests = 0
        jobs.backfillChapters(plans, workspace: ws, approved: jobs.target(.episode), prompt: { instruction, part in
            requests += 1
            let input = instruction + "\n" + part
            #expect(input.contains(title))
            #expect(!input.contains(existingTitle))
            #expect(!input.contains(outsideTitle))
            #expect(!input.contains(bodyMarker))
            #expect(!input.contains("SYNTHETIC_SHOW_ONLY"))
            return reply
        })
        let task = try #require(jobs.task)
        await task.value

        #expect(requests == 1)
        #expect(!jobs.hasServiceWork)
        let written = try fixture.read(mainPath)
        try expectLabels(in: written, equal: [existingTitle: existingShortTitle, title: shortTitle])
        #expect(withoutLabels(written).utf8.elementsEqual(withoutLabels(original).utf8))

        let refreshed = try await fixture.load()
        ws.reload(refreshed)
        let remaining = ChapterBackfill.plans(refreshed)
        #expect(remaining.isEmpty)
        jobs.backfillChapters(remaining, workspace: ws, approved: jobs.target(.episode), prompt: { _, _ in
            requests += 1
            Issue.record("再次运行不应请求已补齐的章节")
            return reply
        })
        await jobs.task?.value
        #expect(requests == 1)
        #expect(try fixture.read(mainPath) == written)
    }

    @Test func cancellingInPromptDiscardsAnOtherwiseValidReply() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let original = document()
        try fixture.write(original, at: mainPath)
        let (ws, jobs) = try await fixture.workspace()
        let plans = ChapterBackfill.plans(try #require(ws.local))
        let reply = response(shortTitle, anchors: ["城市交通", "数据", "采集", "分析"])

        var requests = 0
        jobs.backfillChapters(plans, workspace: ws, approved: jobs.target(.episode), prompt: { _, _ in
            requests += 1
            jobs.task?.cancel()
            return reply
        })
        let task = try #require(jobs.task)
        await task.value

        #expect(requests == 1)
        #expect(task.isCancelled)
        #expect(!jobs.hasServiceWork)
        #expect(try fixture.read(mainPath) == original)
        let refreshed = try await fixture.load()
        #expect(ChapterBackfill.plans(refreshed).map(\.titles) == [[title]])
    }

    @Test func concurrentExternalEditWinsOverTheApprovedSnapshot() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let original = document()
        let externalEdit = original.replacingOccurrences(of: bodyMarker, with: "用户在回填期间修改了正文")
        try fixture.write(original, at: mainPath)
        let (ws, jobs) = try await fixture.workspace()
        let plans = ChapterBackfill.plans(try #require(ws.local))
        let reply = response(shortTitle, anchors: ["城市交通", "数据", "采集", "分析"])

        var requests = 0
        jobs.backfillChapters(plans, workspace: ws, approved: jobs.target(.episode), prompt: { _, _ in
            requests += 1
            try Data(externalEdit.utf8).write(to: fixture.location.folder.appendingPathComponent(mainPath), options: .atomic)
            return reply
        })
        let task = try #require(jobs.task)
        await task.value

        #expect(requests == 1)
        #expect(!jobs.hasServiceWork)
        #expect(try fixture.read(mainPath) == externalEdit)
        let refreshed = try await fixture.load()
        #expect(ChapterBackfill.plans(refreshed).map(\.titles) == [[title]])
    }

    @Test func promptsRunInOrderWithOnlyOneRequestInFlight() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.write(document(), at: mainPath)
        try fixture.write(document(heading: otherTitle), at: otherPath)
        let (ws, jobs) = try await fixture.workspace()
        let plans = ChapterBackfill.plans(try #require(ws.local))
        let first = try #require(plans.first { $0.titles == [title] })
        let second = try #require(plans.first { $0.titles == [otherTitle] })
        let firstReply = response(shortTitle, anchors: ["城市交通", "采集", "分析"])
        let secondReply = response(otherShortTitle, anchors: ["港口物流", "调度", "部署"])

        var events: [String] = []
        var inFlight = 0
        jobs.backfillChapters([first, second], workspace: ws, approved: jobs.target(.episode), prompt: { instruction, part in
            let input = instruction + "\n" + part
            let isFirst = input.contains(title)
            #expect(isFirst != input.contains(otherTitle))
            #expect(inFlight == 0)
            inFlight += 1
            let current = isFirst ? title : otherTitle
            events.append("开始 " + current)
            await Task.yield()
            events.append("结束 " + current)
            inFlight -= 1
            return isFirst ? firstReply : secondReply
        })
        let task = try #require(jobs.task)
        await task.value

        #expect(events == ["开始 " + title, "结束 " + title, "开始 " + otherTitle, "结束 " + otherTitle])
        #expect(!jobs.hasServiceWork)
        try expectLabels(in: fixture.read(mainPath), equal: [existingTitle: existingShortTitle, title: shortTitle])
        try expectLabels(in: fixture.read(otherPath), equal: [existingTitle: existingShortTitle, otherTitle: otherShortTitle])
    }

    private func document(heading: String? = nil, timestamped: Bool = true) -> String {
        let heading = heading ?? title
        let prefix = timestamped ? "[0:00](https://example.com) " : ""
        let body = """
        ## 单集小结

        ### 分段

        #### \(prefix)\(heading)

        \(bodyMarker)

        #### \(existingTitle)

        原有章节正文。

        #### \(boundary)

        边界章节正文。

        ### 观点与分歧

        #### \(outsideTitle)

        附录正文。
        """
        let raw = LibraryWriter.document("合成单集", kind: "播客", source: "SYNTHETIC_SHOW_ONLY", body: body)
        let labels = "spark_chapter_labels: [{\"title\":\"\(existingTitle)\",\"short\":\"\(existingShortTitle)\"}]"
        return "---\ntags: [\"合成标签\"]\n" + labels + "\n" + raw.dropFirst(4)
    }

    private func response(_ short: String, anchors: [String]) -> String {
        let items = anchors.map { "\"\($0)\"" }.joined(separator: ",")
        return #"{"revisions":[{"id":0,"shortTitle":"\#(short)","anchors":[\#(items)]}]}"#
    }

    private func withoutLabels(_ raw: String) -> String {
        raw.components(separatedBy: "\n").filter { !$0.hasPrefix("spark_chapter_labels:") }.joined(separator: "\n")
    }

    private func expectLabels(in raw: String, equal expected: [String: String]) throws {
        let delimiter = try #require(raw.range(of: "\n---\n"))
        let prefix = "spark_chapter_labels:"
        let rows = raw[..<delimiter.lowerBound].split(separator: "\n").filter { $0.hasPrefix(prefix) }
        #expect(rows.count == 1)
        let row = try #require(rows.first)
        let labels = try JSONDecoder().decode([[String: String]].self, from: Data(row.dropFirst(prefix.count).utf8))
        #expect(labels.count == expected.count)
        for (title, short) in expected {
            #expect(labels.contains(["title": title, "short": short]))
        }
    }

    private struct Fixture {
        let location: LibraryLocation
        let suite: String
        let defaults: UserDefaults

        init() throws {
            suite = "SparkChapterBackfillTests." + UUID().uuidString
            defaults = try #require(UserDefaults(suiteName: testSuite(suite)))
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            location = try LibraryLocation(folder)
        }

        func cleanUp() {
            defaults.removePersistentDomain(forName: testSuite(suite))
            try? FileManager.default.removeItem(at: location.folder)
        }

        func write(_ text: String, at path: String) throws {
            try LibraryWriter.write(location, path: path, text: text)
        }

        func read(_ path: String) throws -> String {
            try LibraryWriter.latest(location, path: path)
        }

        @MainActor func load() async throws -> LocalLibrary {
            try await LocalLibrary.load(LocalLibrary.scan(location))
        }

        @MainActor func workspace() async throws -> (Workspace, LibraryJobs) {
            let ws = Workspace(quietDay: true, local: try await load(), defaults: defaults)
            let jobs = try #require(ws.jobs)
            jobs.setProvider(.local, for: .episode)
            jobs.setModel("chapter-backfill-fixture", for: .episode)
            return (ws, jobs)
        }
    }
}
