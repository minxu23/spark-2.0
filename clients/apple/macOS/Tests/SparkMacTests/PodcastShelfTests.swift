import AppKit
import SwiftUI
import Testing
@testable import SparkMac

@MainActor
struct PodcastShelfTests {
    @Test func recentShowsAndUnreadCounts() {
        let calendar = Calendar.current
        let now = calendar.startOfDay(for: .now)
        let names = ["A", "B", "A", "C", "D", "E", "F", "B", "G"]
        let episodes = names.enumerated().map { index, name in
            var article = Article(id: "\(index)", kind: "播客", source: name, title: "第 \(index) 期",
                                  summary: "", sections: [], modified: now)
            article.meta.published = calendar.date(byAdding: .day, value: -index, to: now)
            return article
        }
        let shelf = PodcastShelf(episodes.reversed(), pins: [], seen: ["1"], now: now)
        #expect(shelf.episodes.map(\.id) == episodes.map(\.id))
        #expect(shelf.topicCounts["未分组"] == 7)
        #expect(shelf.featured == ["A", "B", "C", "D"])
        #expect(shelf.others == ["E", "F", "G"])
        #expect(shelf.recentUnread == ["A": 2, "C": 1, "D": 1, "E": 1, "F": 1])
        let pinned = PodcastShelf(episodes, pins: ["G", "B"], seen: [], now: now)
        #expect(pinned.featured == ["G", "B"])
        #expect(pinned.others == ["A", "C", "D", "E", "F"])
        let ws = Workspace()
        ws.catalog.view.status = "未读"
        #expect(ws.catalog.accepts(episodes[0], workspace: ws))
        ws.open(episodes[0])
        #expect(!ws.catalog.accepts(episodes[0], workspace: ws))
    }

    @Test func consistentArtwork() {
        let catalog = ShelfCatalog()
        for names in [["硅谷101", "硅谷 101"], ["SemiAnalysis", "SemiAnalysis Weekly"],
                      ["Huberman Lab", "Huberman Lab Podcast"], ["The Diary Of A CEO", "The Diary of a CEO with Steven Bartlett"]] {
            #expect(ShowArt.artworkIndex(names[0], catalog: catalog) == ShowArt.artworkIndex(names[1], catalog: catalog))
        }
        let shows = ["硅谷 101", "SemiAnalysis", "Huberman Lab", "The Diary Of A CEO"]
        #expect(Set(shows.map { ShowArt.artworkIndex($0, catalog: catalog) }).count == 4)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_PODCAST_SHELF_DIR"] != nil))
    func snapshots() async throws {
        _ = NSApplication.shared
        let dir = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["SPARK_PODCAST_SHELF_DIR"]))
        let root = try WorkflowTests().root()
        defer { try? FileManager.default.removeItem(at: root) }
        let old = PaletteSelection.app.value
        defer { PaletteSelection.app.value = old }
        let prefs = ReaderPreferences(defaults: nil, selection: .app)
        let names = ["硅谷 101", "SemiAnalysis Weekly", "Huberman Lab", "The Diary Of A CEO", "硅谷 101",
                     "科技早知道", "知行小酒馆", "Huberman Lab", "声东击西", "忽左忽右", "无人知晓"]
        let titles = ["走进一座新园区：附近居民最担心哪些事情？", "Next Year in Compute – Plenty of Plans on Paper. What Gets Built First?",
                      "Practice, Patience & Small Wins for a Long Creative Career", "A Family Question: How Do We Keep Rules and Still Listen to Children?",
                      "芯片之后，谁在为 AI 建电厂？", "当智能体开始使用你的电脑", "怎样理解一笔长期投资",
                      "Basics: Paying Attention to Breathing & Simple Ways to Practise Every Day", "城市声音", "历史的细节", "创意与表达"]
        let summaries = ["居民担心的不只是一墙之隔的噪声。新机房要用多少水，扩建电网的钱由谁出？本期走访了园区附近的社区。",
                         "从 GPU 租金、电网接入到网络设备的交付周期，拆解下一轮算力投资中最容易被低估的成本。",
                         "一位运动员回顾反复练习一个动作的经历，谈热爱如何转化成愿意每天回到场地的动力。",
                         "嘉宾从家庭冲突谈起，讨论父母如何理解孩子的情绪，又不轻易放弃必要的边界。",
                         "一座新机房可能几年后才能接入电网。云厂商为什么开始自己买电、建电厂，甚至提前锁定燃料？"]
        let now = Date.now
        let items = names.enumerated().map { index, name in
            var episode = Article(id: "ep-\(index)", kind: "播客", source: name, title: titles[index],
                                  summary: index < summaries.count ? summaries[index] : "", sections: [],
                                  modified: Calendar.current.date(byAdding: .day, value: -(index / 2), to: now))
            episode.meta.seconds = [35, 27, 36, 124, 68, 25, 45, 31, 50, 50, 50][index] * 60
            return episode
        }
        let library = LocalLibrary(location: try LibraryLocation(root), articles: items, skipped: 0)
        let ws = Workspace(local: library)
        ws.libraryScope = "播客"
        let lead = try #require(ws.articles.first { $0.title == titles[7] })
        ws.savedSpots[lead.id] = .init(part: 0, block: 8, percent: 38)
        ws.recentlyRead = [lead.id]
        ws.catalog.mark([lead])
        let scene = WorkspaceView(workspace: ws).environment(prefs)
        for palette in AppPalette.allCases {
            prefs.palette = palette
            try await ShelfTests().capture(scene, CGSize(width: 1440, height: 960), dir, palette.title)
        }
        prefs.palette = .ocean
        let covers = HStack(spacing: 18) {
            ForEach(names.prefix(4), id: \.self) { name in
                let index = ShowArt.artworkIndex(name, catalog: ws.catalog)
                PodcastCover(name: name, index: index, background: PodcastCoverColor.approved(index) ?? 0,
                             revealed: true)
                    .frame(width: 160, height: 160)
            }
        }.environment(prefs).padding(20).background(Theme.paper)
        try await ShelfTests().capture(covers, CGSize(width: 734, height: 200), dir, "封面显色")
        try await ShelfTests().capture(scene, CGSize(width: 1024, height: 800), dir, "窄窗口")
        try await ShelfTests().capture(scene, CGSize(width: 1260, height: 840), dir, "深色", dark: true)
        ws.savedSpots = [:]
        try await ShelfTests().capture(scene, CGSize(width: 1260, height: 840), dir, "首次打开")
        ws.catalog.view.mode = "节目"
        try await ShelfTests().capture(scene, CGSize(width: 1260, height: 840), dir, "节目目录")
    }
}
