import Foundation

struct Article: Identifiable, Sendable, Codable {
    var id: String
    var sparkID: String? = nil
    let kind: String
    let source: String
    let title: String
    let summary: String
    var sections: [String]
    var modified: Date? = nil
    var meta = ShelfMetadata()
    struct Part: Sendable, Codable { let label: String; let index: Int }
    var parts: [Part] = []
    struct Document: Sendable, Codable {
        var path: String
        var markdown: String
        var label = ""
        var tab = "doc"
        var pdf: String?
        var video: String?
    }
    var documents: [Document] = []
    var originals: [String:String] = [:]
    var legacyEntry: String?
    var hasNotes: Bool = false
    var excerpts: [ReviewExtract] = []
    var remark = ""
    var tags: [String] = []
    var tagAliases: [String] = []
    var wasStarred = false
    var wasLater = false

    static let podcast = Self(
        id: "diffusion", kind: "播客", source: "Dwarkesh Podcast", title: "技术扩散的速度，取决于什么？",
        summary: "从实验室的突破走到基础设施改造，中间还有多远。",
        sections: ["基础设施的寿命远长于一个产品周期。",
                   "一项技术扩散的速度，往往由旧设备的替换节奏决定。"]
    )

    static let samples: [Self] = [
        .init(id: "brief", kind: "简报", source: "今日简报", title: "算力扩张，先要过电力这一关",
              summary: "从机房供电到推理预算，再到小模型的纠错训练，今天有三条变化值得留意。",
              sections: BriefStory.items.map { $0.title + " " + $0.fact + " " + $0.insight }),
        .init(id: "grid", kind: "会议", source: "OCP Global Summit", title: "从机柜到电网，重新计算 AI 的成本",
              summary: "数据中心的竞争，正在从采购芯片转向获得稳定的电力。",
              sections: ["把一座数据中心想象成一台巨大的计算机。过去，工程师首先问能装多少颗芯片。今天，规划团队还要回答另一个问题：这块土地，什么时候能接通足够的电力？",
                         "一只机柜的用电需求，取决于装入了多少设备，也取决于它们每天运行多久。每次推理消耗的电力减少，并不能直接推导出整座机房的用电量下降。",
                         "假设每次计算耗电减半，而每天的请求量增加到原来的三倍。在其他条件不变时，每日的总耗电量依然会增长一半。",
                         "一边是以月为单位迭代的芯片，一边是以年为单位规划的电网。两条时间线在哪里相遇，可能比单颗芯片的性能更值得关注。"]),
        .init(id: "reason", kind: "信息", source: "DeepMind Blog", title: "当模型开始规划自己的推理过程",
              summary: "如何在有限的计算预算下，将更多时间分配给困难问题。",
              sections: ["模型有时只需要一次直接回答，有时需要把问题拆成几个可以检验的小问题。",
                         "如何辨认两者，决定了计算资源是否用在了恰当的地方。"]),
        .init(id: "paper", kind: "论文", source: "arXiv", title: "小模型如何从大模型中学会推理？",
              summary: "蒸馏实验中的一个关键变量，是教师如何展示错误与修正。",
              sections: ["教师给出的正确答案只是一个终点。学生需要学习如何找到这条路。",
                         "对照实验可以分开检验两项能力：识别错误和修正推理路径。"]),
        .init(id: "clip", kind: "剪藏", source: "MIT Technology Review", title: "电网会成为新的瓶颈吗？",
              summary: "电力接入周期、用电曲线和选址，开始影响新一轮投资。",
              sections: ["一座机房从签约到投产，需要经过电网评估。机柜可以批量交付，输电线路却要逐段建设。",
                         "比较两个选址时，应同时关注可用容量与接入时间。"]),
        podcast,
        .init(id: "training", kind: "信息", source: "The Decoder", title: "用更少的数据训练更可靠的模型",
              summary: "重新认识训练样本的多样性。", sections: ["覆盖更多场景，有时比重复相同的训练材料更重要。"]),
        .init(id: "note", kind: "随手记", source: "我的随手记", title: "推理成本下降，电力需求也会下降吗？",
              summary: "比较单次请求的耗电量和全年请求总量。", sections: ["如果每次推理用电减半，但请求量增至三倍，总用电仍会增加一半。"]),
        .init(id: "weekly", kind: "报告", source: "阅读复盘", title: "本周阅读复盘 · 从模型走向基础设施",
              summary: "这周的笔记里，有一个反复出现的问题。", sections: ["从芯片到电力，技术落地的周期由谁决定？"]),
        .init(id: "hypothesis", kind: "报告", source: "观点检验", title: "推理成本下降，意味着耗电减少吗？",
              summary: "将原先的判断与最近的两篇资料放在一起。", sections: ["要判断设施耗电量，还需观察请求总量。"])
    ]
}

extension Article {
    static let shelfTabs = ["全部", "随手记", "剪藏", "论文", "信息", "报告", "简报"]
    /// Meetings and podcasts have rows of their own in the sidebar, and pages without the shelf's tabs.
    static let sidebarShelves = ["会议", "播客"]
    /// The categories named beside 「今天」.
    static let todayKinds = ["随手记", "剪藏", "论文", "会议", "播客", "信息", "报告"]
    static let categories = ["全部", "信息", "播客", "会议", "论文", "剪藏", "随手记", "简报", "报告"]
    static let places = ["本机", "Spark Team", "云端"]
    static let shelf = ["brief","reason","grid","paper","diffusion","clip","training","note","weekly","hypothesis"]
        .compactMap { id in samples.first { $0.id == id } }
    var dateLabel: String {
        if let modified { return modified.formatted(.dateTime.month().day().locale(Locale(identifier: "zh_CN"))) }
        return switch id {
        case "brief": "12 月 15 日"
        case "reason": "09:42"
        case "grid": "08:36"
        case "paper": "07:18"
        case "diffusion", "clip", "training": "昨天"
        case "note": "周日"
        case "weekly": "12 月 14 日"
        case "hypothesis": "12 月 8 日"
        default: "刚刚"
        }
    }
    /// The migrated library has other folders and says itself what a file is. Only one that does not is judged by folder and heading.
    /// What Spark 1.0 wrote about one theme of several episodes. It stays with its programme and is no episode of it.
    var isRoundup: Bool {
        guard kind == "播客" else { return false }
        if let material = meta.materialClass { return material == "专题综述" }
        return documents.first?.path.split(separator: "/").dropLast().contains("topics") == true
    }
    /// What Spark 1.0 wrote about a whole programme, as `播客/节目/节目.md` under 「节目总结」. It is no episode of it.
    var isShowSummary: Bool {
        guard kind == "播客", let document = documents.first else { return false }
        if let material = meta.materialClass { return material == "节目综述" }
        let path = document.path.split(separator: "/")
        guard path.count >= 3, path[path.count - 3] == "播客", path[path.count - 1] == path[path.count - 2] + ".md" else { return false }
        return document.markdown.split(whereSeparator: \.isNewline).contains {
            $0.hasPrefix("#") && $0.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces) == "节目总结"
        }
    }
    /// What was written about a meeting or one of its tracks. As the copy for the phone does, it goes by where the file lies:
    /// talks are in `speech`, `notes` and `transcripts`, theme pages in `topics`, and a summary or guide bears the name of its folder.
    var isMeetingSummary: Bool {
        guard kind == "会议", let document = documents.first else { return false }
        if let material = meta.materialClass { return material == "大会综述" || material == "专题综述" }
        let path = document.path.split(separator: "/")
        guard path.count >= 3, path.contains("会议"), !["speech", "notes", "transcripts"].contains(path[path.count - 2]) else { return false }
        if meta.agendaOrder == 0 || path.dropLast().contains("topics") || path[path.count - 1] == path[path.count - 2] + ".md" { return true }
        return document.markdown.split(whereSeparator: \.isNewline).contains {
            $0.hasPrefix("#") && $0.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces) == "大会总结"
        }
    }
    /// Written about episodes or talks and none of them: it stands in no list of what is new, and is not counted.
    var isAbout: Bool { isShowSummary || isRoundup || isMeetingSummary }
    /// The folder of the programme that a note of a podcast lies in, as `…/播客/节目`.
    var showFolder: String? {
        guard kind == "播客", let path = documents.first?.path.split(separator: "/"),
              let at = path.lastIndex(of: "播客"), path.count > at + 2 else { return nil }
        return path[...(at + 1)].joined(separator: "/")
    }
    /// The source as people read it: without the folders that Spark 1.0 keeps for its own order.
    var sourceWord: String {
        source.split(separator: "/").filter { !["根目录遗留", "旧版产物", "topics"].contains($0) }.joined(separator: "/")
    }
    /// The word that lists show for it.
    var kindWord: String { isRoundup ? "主题综述" : kind }
    var place: String {
        switch id {
        case "grid", "diffusion", "hypothesis": "Spark Team"
        case "reason", "paper", "note": "云端"
        default: "本机"
        }
    }
    var ownership: String {
        switch id {
        case "diffusion": "与我共享"
        case "reason", "paper": "公共订阅"
        default: "仅自己"
        }
    }
    var searchableFields: [String] { [title, source, summary, id, remark] + tags + tagAliases + sections }
    func matches(_ query: String) -> Bool {
        searchableFields.contains { $0.localizedCaseInsensitiveContains(query) }
    }
}
