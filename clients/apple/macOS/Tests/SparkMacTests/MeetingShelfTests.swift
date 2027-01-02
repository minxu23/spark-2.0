import AppKit
import SwiftUI
import Testing
@testable import SparkMac

@MainActor struct MeetingShelfTests {
    private let titles = ["OCP Global Summit", "All-In Liquidity", "Agentic AI Summit", "AI Ascent",
                          "Open Compute Project Regional Summit (OCP)", "中国人工智能产业与技术创新高峰论坛",
                          "YC Startup School", "Frontier & Pioneer", "全球开发者大会（WWDC）", "Conference on Neural Information Processing Systems"]
    private let talks = ["从机柜到电网，AI 集群如何跨过供电瓶颈？", "流动性收紧后，谁在为下一轮增长买单？",
                         "从演示到生产，智能体如何可靠地完成长任务？", "从模型到产品，AI 应用的竞争发生在哪里？",
                         "开放硬件的区域协作", "多模态模型的应用进展", "如何找到第一批愿意付费的用户",
                         "科学发现的新工具", "公共数据与隐私", "从研究到部署"]

    private func sample() -> [Article] {
        var items = [Article]()
        for year in 2023...2026 {
            for (i, title) in titles.enumerated() {
                for n in 0...((i + year) % 6 + 3) {
                    let text = n == 0 ? "大会总结" : n == 1 ? talks[i] :
                        ["液冷系统如何控制维护成本？", "开放互联架构的扩展成本", "机柜散热与布线", "供电系统的冗余设计"][n % 4]
                    var item = Article(id: "\(year)-\(i)-\(n)", kind: "会议", source: title, title: text,
                                       summary: "机柜功耗的提高改变了整座机房的设计。供电、散热和互联需要放在同一张图上，才能判断扩容的真正限制。",
                                       sections: [], modified: Date.now.addingTimeInterval(-Double((2026-year)*500 + i + (n == 0 ? 100 : n*12))*86400))
                    item.meta.year = String(year)
                    item.meta.speaker = ["张宁", "陈默", "周远", "吴一帆"][(i+n)%4]
                    item.meta.format = ["圆桌讨论", "主旨演讲", "专题分享"][n%3]
                    item.meta.agendaOrder = n
                    item.meta.subject = ["计算基础设施", "创业与投资", "人工智能"][i%3]
                    items.append(item)
                }
            }
        }
        return items
    }

    @Test func filterAndCoverColors() {
        #expect(MediaFilterList.matches(titles[9], query: "NeurIPS", aliases: [:]))
        #expect(MediaFilterList.matches(titles[9], query: "神经", aliases: [titles[9]: "神经信息"]))
        #expect(!MediaFilterList.matches(titles[9], query: "OCP", aliases: [:]))
        let approved: [String: UInt32] = [
            "OCP Global Summit": 0x588021, "OCP APAC": 0x588021, titles[4]: 0x588021,
            "All-In Liquidity": 0x946E0F, "Agentic AI Summit": 0x1F72DE, "AI Ascent": 0x0D8561,
            "YC Startup School": 0xBD5713, "Frontier & Pioneer": 0x6868D5,
            "Mistral AI Now": 0xCD4714, "Design Matters": 0xC44D4D,
            "Conference on Neural Information Processing Systems": 0x915CC4, "全球开发者大会（WWDC）": 0x646FB7
        ]
        for (title, expected) in approved {
            #expect(Meeting.coverRGB(title) == expected)
        }
        #expect(Meeting.coverRGB("All‑In Liquidity Summit") == 0x946E0F)
        #expect(Meeting.coverRGB("NeurIPS") == 0x915CC4)
        #expect(Meeting.coverRGB("WWDC") == 0x646FB7)
        #expect(Meeting.coverRGB("All-In Davos") == 0xC34E35)
        #expect(Meeting.coverRGB("AI Research Days") == 0x7965C8)
        for rgb in Set(Meeting.coverPalette).union(approved.values) {
            let channels = [16, 8, 0].map { Double(rgb >> $0 & 255) / 255 }
            let linear = channels.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
            let brightness = linear[0] * 0.2126 + linear[1] * 0.7152 + linear[2] * 0.0722
            #expect(1.05 / (0.05 + brightness) >= 4.5)
        }
    }

    @Test func coverVisibilityAndSeriesIdentity() throws {
        let items = sample()
        let current = try #require(items.first { $0.id == "2026-0-1" })
        let previous = try #require(items.first { $0.id == "2025-0-1" })
        let custom = try #require(MeetingCoverName.fit("开放计算峰会"))
        let tile = MeetingCover(item: current, title: custom)
        let detail = MeetingCover(item: previous, title: .automatic(previous.seriesName), permanent: true)
        #expect(!tile.face(hovered: false, focused: false).revealed)
        #expect(tile.face(hovered: true, focused: false).revealed)
        #expect(tile.face(hovered: false, focused: true).revealed)
        #expect(detail.face(hovered: false, focused: false).revealed)
        #expect(tile.face(hovered: true, focused: false).color == detail.face(hovered: false, focused: false).color)
    }

    @Test func labels() throws {
        #expect(MeetingCoverName.automatic("AI Ascent").text == "AI Ascent")
        #expect(MeetingCoverName.automatic("OCP Global Summit").text.split(separator: "\n").count == 2)
        #expect(MeetingCoverName.automatic(titles[4]).text == "OCP")
        #expect(MeetingCoverName.fit("计算峰会（OCP）") != nil)
        #expect(MeetingCoverName.automatic("计算峰会（OCP）").text == "OCP")
        #expect(MeetingCoverName.automatic("NeurIPS (Neural Information Processing Systems)").text == "NeurIPS")
        #expect(MeetingCoverName.automatic("国际机器人大会（简称：机博会）").text == "机博会")
        #expect(MeetingCoverName.automatic(titles[8]).text == "WWDC")
        #expect(MeetingCoverName.automatic(titles[9]).text == "NeurIPS")
        #expect(MeetingCoverName.abbreviation("Cloud Forum (Online)") == nil)
        #expect(MeetingCoverName.abbreviation("Cloud Forum (APAC)") == nil)
        #expect(MeetingCoverName.automatic("Open Research and Technology Innovation Conference").text.hasSuffix("…"))
        #expect(MeetingCoverName.fit(String(repeating: "中", count: 26)) == nil)
        #expect(MeetingCoverName.fit("人工智能产业论坛")?.singleLine == "人工智能产业论坛")
        #expect(try MeetingCoverName.decode(#"{"text":"AI Forum"}"#) == "AI Forum")
        #expect(throws: (any Error).self) { try MeetingCoverName.decode(#"{"text":"2026 AI"}"#) }
        for name in titles {
            let layout = MeetingCoverName.automatic(name)
            #expect(layout.text.split(separator: "\n").count <= 2)
            #expect(layout.size >= 16)
        }
    }

    @Test func aliasesAndHistory() async throws {
        let folder = try WorkflowTests().root()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try #require(UserDefaults(suiteName: testSuite("meetings-" + UUID().uuidString)))
        let items = sample()
        let library = LocalLibrary(location: try LibraryLocation(folder), articles: items, skipped: 0)
        let ws = Workspace(local: library, defaults: store)
        ws.libraryScope = "会议"
        let index = MeetingIndex(items, all: items)
        #expect(index.editions.count == 40 && index.series.count == 10)
        #expect(index.editions.first?.edition == "OCP Global Summit · 2026")
        #expect(index.counts[titles[1]]?.count == 4)
        ws.catalog.setMeetingName("开放计算峰会", for: titles[0])
        let restored = ShelfCatalog()
        restored.configure(library, defaults: store)
        #expect(restored.meetingTitle(titles[0]).singleLine == "开放计算峰会")
        let found = try await ShelfPage.search(items, "开放计算峰会", names: restored.meetingNames)
        #expect(found == Set(items.filter { $0.seriesName == titles[0] }.map(\.id)))
        #expect(try await ShelfPage.search(items, titles[0]) == found)
        restored.setMeetingName("", for: titles[0])
        #expect(restored.meetingNames.isEmpty)
        restored.setMeetingName("神经信息", for: titles[9])
        #expect(restored.meetingTitle(titles[9]).text == "神经信息")
        let neurips = try await ShelfPage.search(items, "NeurIPS", names: restored.meetingNames)
        #expect(neurips == Set(items.filter { $0.seriesName == titles[9] }.map(\.id)))
        let edition = try await ShelfPage.search(items, "neurips 2026", names: restored.meetingNames)
        #expect(edition == Set(items.filter { $0.seriesName == titles[9] && $0.eventYear == "2026" }.map(\.id)))
        #expect(try await ShelfPage.search(items, "神经信息 2026", names: restored.meetingNames) == edition)
        restored.setMeetingName("", for: titles[9])
        #expect(restored.meetingTitle(titles[9]).text == "NeurIPS")
        ws.catalog.view.mode = "年表"
        ws.catalog.view.year = "2026"
        ws.catalog.drill("OCP Global Summit · 2026", workspace: ws)
        ws.catalog.back(ws)
        #expect(ws.catalog.view.mode == "年表" && ws.catalog.view.year == "2026")
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_MEETING_SHELF_DIR"] != nil))
    func snapshots() async throws {
        _ = NSApplication.shared
        let dir = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["SPARK_MEETING_SHELF_DIR"]))
        let root = try WorkflowTests().root()
        defer { try? FileManager.default.removeItem(at: root) }
        let old = PaletteSelection.app.value
        defer { PaletteSelection.app.value = old }
        let prefs = ReaderPreferences(defaults: nil, selection: .app)
        prefs.palette = .ocean
        let ws = Workspace(local: LocalLibrary(location: try LibraryLocation(root), articles: sample(), skipped: 0))
        ws.libraryScope = "会议"
        let item = try #require(ws.articles.first { $0.id == "2026-0-2" })
        ws.savedSpots[item.id] = .init(part: 0, block: 1, percent: 38)
        ws.recentlyRead = [item.id]
        let scene = WorkspaceView(workspace: ws).environment(prefs)
        let examples = [0, 1, 2, 3, 6, 7].compactMap { n in ws.articles.first { $0.id == "2026-\(n)-1" } }
        let strip = VStack(alignment: .leading, spacing: 16) {
            ForEach([false, true], id: \.self) { reveal in
                Text(reveal ? "悬停时的品牌色" : "默认状态").font(.headline)
                HStack(spacing: 16) {
                    ForEach(examples) { example in
                        MeetingCover(item: example, title: .automatic(example.seriesName))
                            .face(hovered: reveal, focused: false).frame(width: 150, height: 150)
                    }
                }
            }
        }.frame(width: 1040, height: 436).foregroundStyle(Theme.ink).background(Theme.paper).environment(prefs)
        try await ShelfTests().capture(strip, CGSize(width: 1040, height: 436), dir, "会议品牌色")
        let filters = MediaFilterList(field: .series, values: titles, selection: titles[0], aliases: [:]) { _ in }
        try await ShelfTests().capture(filters.environment(prefs).frame(width: 314, height: 360).background(Theme.soft),
                                       CGSize(width: 314, height: 360), dir, "会议系列菜单")
        let size = CGSize(width: 1440, height: 960)
        for mode in ["首页", "封面", "年表", "目录", "演讲"] {
            ws.catalog.view.mode = mode
            try await ShelfTests().capture(scene, size, dir, "会议" + mode)
        }
        ws.catalog.drill(item.edition, workspace: ws)
        try await ShelfTests().capture(scene, size, dir, "会议详情")
        try await ShelfTests().capture(scene, CGSize(width: 1024, height: 820), dir, "会议窄窗", dark: true)
        let long = try #require(ws.articles.first { $0.seriesName == titles[4] })
        try await ShelfTests().capture(MeetingNameEditor(ws: ws, item: long).environment(prefs)
                                       .frame(width: 550, height: 360).background(Theme.paper),
                                       CGSize(width: 550, height: 360), dir, "会议简称")
    }
}
