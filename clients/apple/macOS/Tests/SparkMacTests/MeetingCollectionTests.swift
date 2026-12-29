import Foundation
import Testing
@testable import SparkMac

/// Every meeting, page and answer here is made up.
@MainActor
struct MeetingCollectionTests {
    private let page = """
        <html><head><script>var fake='<div class="event"><a href="https://youtu.be/zzzzzzzzzzz">x</a></div>'</script></head><body>
        <div class="agenda-tab">主会场 - 周一</div><div class="agenda-tab">分会场 - 周二</div><div class="agenda-tab">分会场 - 周一</div>
        <section class="resource-container"><div class="event"><span class="event-time">1:30 PM</span><b class="event-title">下午场 &amp; 讨论 [Video]</b>
          <p class="speaker"><i class="speaker-name">甲</i><a href="https://www.youtube.com/watch?v=aaaaaaaaaa1&amp;t=3">看</a></p></div>
          <div class="event"><span class="event-time">9:15 AM</span><b class="event-title">开场</b><img src=x><br>
          <i class="speaker-name">乙</i><i class="speaker-name">丙</i><a href='https://youtu.be/aaaaaaaaaa2'>看</a></div></section>
        <section class="resource-container"><div class="session-header"><h3 class="session-title">圆桌</h3></div>
          <div class="event"><span class="event-time">9:00 AM</span><a href="https://youtu.be/aaaaaaaaaa3">看</a></div></section>
        <section class="resource-container"><div class="event"><span class="event-time">9:15 AM</span><b class="event-title">同时</b>
          <a href="https://youtu.be/aaaaaaaaaa4">看</a></div></section></body></html>
        """

    @Test func agendaPagesGiveOrderTimeAndSpeakers() throws {
        let agenda = MeetingAgenda(page: page)
        #expect(agenda.places.sorted { $0.value.order < $1.value.order }.map(\.key) == ["aaaaaaaaaa2", "aaaaaaaaaa4", "aaaaaaaaaa1", "aaaaaaaaaa3"])
        let opening = try #require(agenda.places["aaaaaaaaaa2"]), panel = try #require(agenda.places["aaaaaaaaaa3"])
        #expect(opening.speaker == "乙、丙" && opening.track == "主会场" && opening.day == "周一" && opening.time == "9:15 AM")
        #expect(agenda.places["aaaaaaaaaa1"]?.title == "下午场 & 讨论")
        #expect(panel.title == "圆桌" && panel.day == "周二")
        #expect(MeetingAgenda(page: "<p><a href='https://youtu.be/bbbbbbbbbb2'>二</a><a href='https://youtu.be/bbbbbbbbbb1'>一</a></p>").places["bbbbbbbbbb1"]?.order == 2)
        #expect(MeetingAgenda(page: "<div <<a b='").places.isEmpty)
        let field = MeetingAgenda.Place(order: 3, track: "甲\"\n---\n乙").fields
        #expect(field == "agenda_order: 3\ntrack: \"甲” --- 乙\"\n")
    }

    @Test func schedulesInsideAScriptMatchByTitle() throws {
        let url = try #require(URL(string: "https://sample.fnvirtual.app/a"))
        #expect(MeetingAgenda.script(of: "<script src='https://evil.invalid/app-1f.js'></script><script src=\"/app-0a1f.js\">", at: url)?.absoluteString
            == "https://sample.fnvirtual.app/app-0a1f.js")
        let script = #"a=JSON.parse('{"time_zone_id":"Europe/Amsterdam"}');b=JSON.parse('[{"id":2,"title":"Cooling at scale \u0026 beyond","start_date":1780301700,"track":{"name":"B"},"speakers":[{"first_name":"Ann","last_name":"O\'Neil"}]},{"id":1,"title":"Opening words","start_date":1780300800,"track":{"name":"A"}}]')"#
        let agenda = try MeetingAgenda(script: script)
        #expect(agenda.sessions.map(\.title) == ["Opening words", "Cooling at scale & beyond"])
        #expect(agenda.sessions[1].speaker == "Ann O'Neil" && agenda.sessions[1].order == 2)
        #expect(agenda.sessions[0].day == "2026-06-01" && agenda.sessions[0].time == "10:00")
        let topics = agenda.placing([.init(id: "aaaaaaaaaa1", title: "1234 Cooling at Scale and Beyond"), .init(id: "aaaaaaaaaa2", title: "Something else")])
        #expect(topics[0].place?.track == "B" && topics[1].place == nil)
        var twins = MeetingAgenda()
        twins.sessions = [.init(order: 1, title: "Panel on power"), .init(order: 2, title: "Panel on power")]
        #expect(twins.placing([.init(id: "aaaaaaaaaa1", title: "Panel on power")])[0].place == nil)
        #expect(throws: LibraryWriter.Failure.self) { try MeetingAgenda(script: "JSON.parse('[1]')") }
    }

    @Test func linksAndListsBecomeTopics() async throws {
        let text = "看 https://www.youtube.com/playlist?list=PL0123456789（全部）https://youtu.be/aaaaaaaaaa1 https://www.youtube.com/watch?v=aaaaaaaaaa1&list=PL9876543210 http://youtu.be/aaaaaaaaaa2 https://example.invalid/x"
        let links = MeetingSource.links(text)
        #expect(links.map(\.absoluteString) == ["https://www.youtube.com/playlist?list=PL0123456789", "https://www.youtube.com/watch?v=aaaaaaaaaa1"])
        var source = try await MeetingSource.read(links) { url in
            guard url.path == "/playlist" else { throw LibraryWriter.Failure("不公开") }
            return Data(#"{"title":"示例大会","playlist_count":4,"entries":[{"id":"aaaaaaaaaa1","title":"下午","duration":600},{"id":"aaaaaaaaaa2","title":"开场"},{"id":"aaaaaaaaaa9","title":"[Private video]"}]}"#.utf8)
        }
        #expect(source.title == "示例大会" && source.topics.map(\.id) == ["aaaaaaaaaa1", "aaaaaaaaaa2"])
        #expect(source.problems.count == 2 && source.problems[0].contains("2 个视频"))
        let page = page
        try await source.arrange(#require(URL(string: "https://example.invalid/agenda"))) { _ in Data(page.utf8) }
        #expect(source.topics.map(\.id) == ["aaaaaaaaaa2", "aaaaaaaaaa4", "aaaaaaaaaa1", "aaaaaaaaaa3"])
    }

    private func workspace() async throws -> (Workspace, LibraryJobs, LibraryLocation) {
        let location = try LibraryLocation(WorkflowTests().root())
        let library = try await LocalLibrary.load(LocalLibrary.scan(location))
        let defaults = try #require(UserDefaults(suiteName: testSuite("Meeting-\(UUID())")))
        let workspace = Workspace(quietDay: false, local: library, defaults: defaults)
        return (workspace, try #require(workspace.jobs), location)
    }

    @Test func agendaColorSurvivesCollection() async throws {
        let (workspace, jobs, location) = try await workspace()
        defer { try? FileManager.default.removeItem(at: location.folder) }
        var source = MeetingSource(topics: [MeetingTopic(id: "aaaaaaaaaa1", title: "Alpha")])
        let site = try #require(URL(string: "https://exampleconf.org/agenda"))
        try await source.arrange(site) { _ in
            Data("<style>:root { --primary: #1A73E8; }</style>".utf8)
        }
        let brand = try #require(source.brand)
        jobs.collectMeeting(source.topics, name: "示例大会 2026", source: source.topics[0].url, mode: .link,
                            workspace: workspace, approval: nil, brand: brand)
        await jobs.task?.value
        let note = try #require(workspace.articles.first { $0.kind == "会议" })
        #expect(note.seriesName == "示例大会")
        for _ in 0..<100 where workspace.catalog.meetingColors[note.seriesName] == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(workspace.catalog.meetingColors[note.seriesName] == 0x1F72DE)
    }

    @Test func onlyChosenSessionsAreCollectedInTheOrderOfTheProgram() async throws {
        let (workspace, jobs, location) = try await workspace()
        let source = try #require(URL(string: "https://www.youtube.com/playlist?list=PL0123456789"))
        let topics = [MeetingTopic(id: "aaaaaaaaaa1", title: "Alpha", place: .init(order: 7, day: "2026-06-01", time: "13:00", track: "主会场", speaker: "甲")),
                      MeetingTopic(id: "aaaaaaaaaa2", title: "Beta", place: .init(order: 2, day: "2026-06-01"))]
        var collected = Set<String>()
        jobs.collectMeeting(topics, name: "示例大会 2026", source: source, mode: .link, workspace: workspace, approval: nil) { collected = $1; #expect($0.isEmpty) }
        await jobs.task?.value
        #expect(collected == ["aaaaaaaaaa1", "aaaaaaaaaa2"], "\(jobs.importSummary)")
        let sessions = try #require(workspace.local).articles.filter { $0.kind == "会议" }
        #expect(sessions.count == 2 && Set(sessions.map(\.edition)).count == 1)
        let alpha = try #require(sessions.first { $0.title == "Alpha" }), beta = try #require(sessions.first { $0.title == "Beta" })
        #expect(alpha.meta.speaker == "甲" && alpha.meta.agendaOrder == 7)
        #expect(workspace.catalog.order[beta.id] == 1 && workspace.catalog.order[alpha.id] == 2)
        #expect(alpha.documents.first?.path.hasPrefix("Spark/会议/示例大会 2026/") == true)

        let library = try #require(workspace.local)
        let rows = try MeetingCollection.rows(topics + [.init(id: "aaaaaaaaaa3", title: "Gamma")], feed: .meeting("示例大会 2026", source: source), library: library)
        #expect(rows["aaaaaaaaaa1"]?.status != .pending && rows["aaaaaaaaaa3"]?.status == .pending)
        #expect(try LibraryLocation(location.folder) == location)
    }

    private func answers(_ instruction: String) -> String {
        instruction == MeetingSummary.first
            ? #"{"overview":["概览一段。"],"trends":[{"title":"趋势","text":"说明。","topics":[2,9]}]}"#
            : #"{"talks":[{"id":1,"why":"值得看。"},{"id":8,"why":"不存在"}],"themes":[{"name":"主题","text":"看点。","topics":[1,2,2]}]}"#
    }

    @Test func summaryLinksToItsSessionsAndKeepsEdits() async throws {
        let (workspace, jobs, location) = try await workspace()
        for (name, title) in [("a", "甲题"), ("b", "乙题 [1]")] {
            try LibraryWriter.write(location, path: "Spark/会议/示例大会 2026/transcripts/\(name).md",
                text: LibraryWriter.document(title, kind: "会议", source: "示例大会 2026", body: "## 单集小结\n\n**要点\(name)**\n\n- [0:10](<https://youtu.be/x>) 细节\n\n## 整理稿\n\n不该发送的全文"))
        }
        workspace.reload(try await LocalLibrary.load(LocalLibrary.scan(location)))
        func topics() -> [MeetingSummary.Topic] { workspace.articles.filter { $0.kind == "会议" }.sorted { $0.title > $1.title }.compactMap(MeetingSummary.topic) }
        let first = topics()
        #expect(first.count == 2)
        let summary = MeetingSummary(name: "示例大会 2026", topics: first)
        let material = summary.material(4000)
        #expect(material.contains("要点a") && !material.contains("不该发送") && !material.contains("youtu.be"))
        #expect(summary.material(60).count <= 60)
        let approval = jobs.meetingTarget.provider == .local ? nil : jobs.meetingTarget
        let setup = jobs.meetingTarget.model.isEmpty
        if setup { jobs.model = "fixture" }
        let reply = answers
        jobs.summarizeMeeting(summary, workspace: workspace, approval: setup ? (jobs.meetingTarget.provider == .local ? nil : jobs.meetingTarget) : approval,
                              ask: { instruction, _ in await MainActor.run { reply(instruction) } })
        await jobs.task?.value
        let path = "Spark/会议/示例大会 2026/" + LibraryWriter.dayStamp(.now) + "_大会总结：示例大会 2026.md"
        let made = try LibraryWriter.latest(location, path: path)
        #expect(MeetingSummary.untouched(made))
        #expect(made.contains("](<transcripts/a.md>)") && made.contains("乙题 ［1］") && !made.contains("不存在"))
        let note = try #require(workspace.articles.first { $0.documents.first?.path == path })
        #expect(MeetingSummary.isSummary(note) && MeetingSummary.topic(note) == nil && note.edition == workspace.articles.first { $0.title == "甲题" }?.edition)
        #expect(topics().count == 2)

        // A second one replaces the first, and an edited one stays.
        let library = try #require(workspace.local)
        #expect(try summary.store({ _ in "新" }, folder: "Spark/会议/示例大会 2026", library: library) { _ in true } == path)
        let second = try LibraryWriter.latest(location, path: path)
        #expect(MeetingSummary.untouched(second))
        try LibraryWriter.write(location, path: path, text: second + "\n我的补充\n", expected: second)
        #expect(try summary.store({ _ in "再新" }, folder: "Spark/会议/示例大会 2026", library: library) { _ in true }.hasSuffix("_大会总结：示例大会 2026_2.md"))
        #expect(try LibraryWriter.latest(location, path: path).contains("我的补充"))
    }

    @Test func pastedPassagesKeepTheirLinks() {
        let text = "上午 https://youtu.be/aaaaaaaaaa1，下午 https://youtu.be/aaaaaaaaaa2。 See https://youtu.be/aaaaaaaaaa3. (https://youtu.be/aaaaaaaaaa4) https://youtu.be/short"
        #expect(MeetingSource.links(text).map { String($0.absoluteString.suffix(1)) } == ["1", "2", "3", "4"])
        #expect(MeetingSource.unread(text) == ["https://youtu.be/short"])
    }

    @Test func longTitlesLeaveRoomForTheSummaries() {
        let topics = (0..<40).map { MeetingSummary.Topic(id: "\($0)", title: String(repeating: "t", count: 140), path: "a.md", material: String(repeating: "s", count: 500)) }
        let material = MeetingSummary(name: "会", topics: topics).material(4200)
        #expect(material.count <= 4200 && material.count(where: { $0 == "s" }) >= 40 * 40)
    }

    @Test func oneCollectionIsOneMeetingOnTheShelf() async throws {
        let (workspace, jobs, _) = try await workspace()
        let source = try #require(URL(string: "https://www.youtube.com/playlist?list=PL0123456789"))
        func collect(_ topics: [MeetingTopic]) async {
            jobs.collectMeeting(topics, name: "GTC: 示例", source: source, mode: .link, workspace: workspace, approval: nil)
            await jobs.task?.value
        }
        await collect([.init(id: "aaaaaaaaaa1", title: "Alpha", place: .init(order: 1, day: "2025-06-01")), .init(id: "aaaaaaaaaa2", title: "No place")])
        await collect([.init(id: "aaaaaaaaaa3", title: "Next year", place: .init(order: 1, day: "2026-06-01"))])
        let meetings = Meeting.grouped(workspace.articles)
        #expect(Set(meetings.map(\.year)) == ["2025", "2026"] && meetings.map(\.articles.count).sorted() == [1, 2])

        let library = try #require(workspace.local), article = try #require(meetings.first { $0.year == "2025" }?.articles.first)
        let folder = "Spark/会议/共用"
        var paths = [String]()
        for year in ["2025", "2026"] {
            let summary = MeetingSummary(name: "GTC: 示例", topics: [], series: article.seriesName, year: year)
            paths.append(try summary.store({ _ in year }, folder: folder, library: library) { _ in true })
        }
        let day = LibraryWriter.dayStamp(.now)
        #expect(paths == ["2025", "2026"].map { folder + "/" + day + "_大会总结：GTC 示例 " + $0 + ".md" })

        // A long name keeps the year.
        let long = String(repeating: "长", count: 70)
        let both = try ["2025", "2026"].map { year in try MeetingSummary(name: long, topics: [], year: year).store({ _ in year }, folder: folder, library: library) { _ in true } }
        #expect(both[0].hasSuffix(" 2025.md") && both[1].hasSuffix(" 2026.md"))

        // One made under the old name is replaced where it lies.
        let old = MeetingSummary(name: "旧会", topics: [])
        try LibraryWriter.write(library.location, path: folder + "/大会总结.md", text: old.file("旧会 大会总结", body: "旧"))
        #expect(try old.store({ _ in "新" }, folder: folder, library: library) { _ in true } == folder + "/大会总结.md")
        let fresh = try await LocalLibrary.load(LocalLibrary.scan(library.location))
        #expect(fresh.articles.first { $0.documents.first?.path == paths[0] }?.edition == article.edition)
    }

    @Test func incompleteAnswersAreRefused() throws {
        #expect(throws: LibraryWriter.Failure.self) { try MeetingSummary.decode(MeetingSummary.Views.self, "{}") }
        let summary = MeetingSummary(name: "会", topics: [.init(id: "1", title: "题", path: "Spark/会议/会/a#1.md", material: "x")])
        let empty = MeetingSummary.Overview(overview: [" "], trends: [])
        #expect(throws: LibraryWriter.Failure.self) { try summary.markdown(empty, .init(talks: [], themes: []), at: "Spark/会议/会/大会总结.md", model: "m") }
        #expect(MeetingSummary.relative("Spark/会议/会/a#1.md", from: "Spark/会议/会/大会总结.md") == "a%231.md")
        #expect(MeetingSummary.relative("output/b.md", from: "Spark/会议/x.md") == "../../output/b.md")
    }
}
