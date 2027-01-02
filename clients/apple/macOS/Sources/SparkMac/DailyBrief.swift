import SwiftUI

struct BriefStory {
    let topic: String
    let title: String
    let fact: String
    let insight: String
    let sources: [String]

    static let introduction = "上周你问，推理成本下降，意味着耗电减少吗？今天从机房的供电计划说起，再看模型怎样分配算力、学习纠错。"
    static let items: [BriefStory] = [
        .init(topic: "算力与能源", title: "机柜到货，电网却未必就绪",
              fact: "OCP 的演讲把供电时间列入机房的建设计划。即使设备已经到货，项目仍要等到电网能提供足够的电力才能投产。",
              insight: "单次推理更省电，总用电量仍可能上升。假设每次耗电减半，请求量增至三倍，总用电量就会增加一半。评估扩建需求时，还要看请求量。",
              sources: ["grid", "clip", "hypothesis"]),
        .init(topic: "推理效率", title: "模型开始按问题难度分配算力",
              fact: "DeepMind 讨论了如何在有限的计算预算里，让模型直接回答简单问题，把更多时间留给需要分步验证的难题。",
              insight: "比较两个模型的推理成本时，可以把简单和困难的问题分开看。平均成本下降，可能只是简单问题占比更高。",
              sources: ["reason"]),
        .init(topic: "模型训练", title: "小模型如何从老师的错误中学习",
              fact: "这篇蒸馏研究关注教师模型如何展示出错和修正的过程。学生模型可以看到推理在哪一步走偏，又怎样回到正确路径。",
              insight: "下次评估小模型，可以给它一道带有错误前提的题，观察它能否主动发现问题。这比只核对最后的答案更能检验纠错能力。",
              sources: ["paper", "training"])
    ]
    static let duration = "\(items.count) 条要点　·　约 2 分钟"
}

extension Article {
    /// The one that a model wrote on the phone. It says more than the excerpts that this Mac puts together.
    var isWrittenBrief: Bool { kind == "简报" && source == "今日简报" }

    var briefDate: Date? {
        let whole = documents.first?.markdown ?? sections.first ?? ""
        // The phone writes the time below the sources.
        for prefix in [String(whole.prefix(600)), "# " + title] + (isWrittenBrief ? [String(whole.suffix(400))] : []) {
            if let stamp = prefix.firstMatch(of: #/(?m)^(?:(?:- )?生成时间[：:]|# 信息简报 · ) *(\d{4})(?:年|-)(\d{1,2})(?:月|-)(\d{1,2})日? (\d{2}):(\d{2})/#),
               let year = Int(stamp.1), let month = Int(stamp.2), let day = Int(stamp.3),
               let hour = Int(stamp.4), let minute = Int(stamp.5) {
                let calendar = Calendar.current
                let value = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)
                if value.isValidDate(in: calendar) { return calendar.date(from: value) }
            }
        }
        return meta.published ?? modified
    }

    var briefHeadings: [String] {
        guard documents.count == 1 else { return [] }
        let headings = sections.compactMap(Self.localHeading).filter { (2...3).contains($0.level) }
        let top = headings.filter { $0.level == 2 }
        let visible = top.count > 1 ? top : headings
        let counts = Dictionary(grouping: headings, by: { $0.title }).mapValues(\.count)
        return visible.map { $0.title }.filter { counts[$0] == 1 && !$0.isEmpty }
    }
}

extension Workspace {
    func hasReadBrief(_ article: Article) -> Bool {
        journal?.flag("briefRead", article.id) ?? ((progress[article.id] ?? 0) >= 100)
    }

    func markTodayBriefRead(_ article: Article) {
        journal?.setFlag("briefRead", article.id, value: true)
    }

    func openTodayBrief(_ article: Article, heading: String? = nil, fromStart: Bool = false) {
        let read = hasReadBrief(article)
        // 先保留本期的已读状态。跳转、短文触底和重读只更新阅读位置。
        if journal?.flag("briefRead", article.id) == nil {
            journal?.setFlag("briefRead", article.id, value: read)
        }
        if fromStart { savedSpots[article.id] = nil }
        if let heading {
            cite(article, ReviewExtract(text: heading, target: "evidence"))
        } else {
            open(article)
        }
    }
}

struct BriefSection: View {
    let workspace: Workspace
    let index: Int
    let assistantName: String
    @Environment(ReaderPreferences.self) private var prefs

    var body: some View {
        let story = BriefStory.items[index]
        let style = prefs.layout
        VStack(alignment: .leading, spacing: style.gap * style.size) {
            Rectangle().fill(Theme.rule).frame(height: 1)
            VStack(alignment: .leading, spacing: 8) {
                Text(String(format: "%02d　%@", index+1, story.topic))
                    .font(.system(size: 13, weight: .semibold)).tracking(0.52).foregroundStyle(prefs.accent)
                Text(story.title).font(prefs.briefFont(22 * style.scale, .bold)).chineseSigns(prefs.briefHeading)
                    .headingInk(prefs.briefHeading, color: style.tinted ? prefs.accent : Theme.ink)
                    .frame(minHeight: 33 * style.scale)
                    .accessibilityAddTraits(.isHeader)
            }.padding(.top, 5.5)
            ReadingParagraph(text: story.fact, style: style, prefix: "原文要点", prefixColor: Theme.muted)
            ReadingParagraph(text: story.insight, style: style, prefix: assistantName + " 判断", prefixColor: prefs.accent)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 27) { sources(story) }.fixedSize()
                VStack(alignment: .leading, spacing: 10) { sources(story) }
            }.padding(.vertical, 6)
        }.padding(.vertical, 9.5)
    }

    private func sources(_ story: BriefStory) -> some View {
        ForEach(story.sources, id: \.self) { id in
            if let source = workspace.articles.first(where: { $0.id == id }) {
                Button {
                    workspace.location = index
                    workspace.open(source)
                } label: {
                    HStack(spacing: 5) {
                        Text(id == "hypothesis" ? "上周的复盘" : source.source)
                        Image(systemName: "chevron.right").font(.system(size: 10))
                    }.font(.system(size: 14, weight: .medium))
                }.buttonStyle(.plain).foregroundStyle(prefs.accent).help(source.title)
            }
        }
    }
}
