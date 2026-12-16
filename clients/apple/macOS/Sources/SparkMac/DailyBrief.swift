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

struct DailyBrief: View {
    @Environment(ReaderPreferences.self) private var prefs
    @State private var hovered = false
    let workspace: Workspace
    private let article = Article.samples[0]

    var body: some View {
        if workspace.briefRead {
            Button { workspace.open(article) } label: {
                HStack(spacing: 12) {
                    Text("今日简报").fontWeight(.semibold)
                    Text("已读").foregroundStyle(Theme.muted)
                    Text(article.title).font(prefs.briefFont(16, .medium)).lineLimit(1)
                    Spacer()
                    Text("重读 →").foregroundStyle(prefs.accent)
                }.frame(minHeight: 26).contentShape(Rectangle())
            }.buttonStyle(.plain)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                Button { workspace.open(article) } label: {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 8) {
                            ToolbarIcon(symbol: "sun.horizon").foregroundStyle(prefs.signal)
                            Text("今日简报").font(prefs.briefFont(13, .semibold)).tracking(0.5)
                                .foregroundStyle(prefs.green ? prefs.accent : Theme.ink)
                            Rectangle().fill(Theme.rule).frame(height: 1).padding(.horizontal, 7)
                            Text(BriefStory.duration).foregroundStyle(Theme.muted)
                        }.frame(height: 20)
                        HStack(spacing: 12) {
                            Text(article.title).font(prefs.briefFont(29.55, .bold))
                                .headingInk(prefs.briefHeading, color: hovered ? prefs.accent : Theme.ink).offset(y: -1)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                            Text("→").font(.system(size: 18)).foregroundStyle(prefs.signal)
                                .frame(width: 32, height: 32)
                                .background(hovered ? Theme.soft : .clear, in: Circle())
                                .overlay { Circle().stroke(hovered ? prefs.control : Theme.rule) }
                                .accessibilityHidden(true)
                        }.frame(minHeight: 43).padding(.top, 16).padding(.bottom, 8.5)
                        Text("上周你问过机房用电。若单次耗电减半，请求量增至三倍，总耗电仍会增加一半。")
                            .font(.system(size: 15)).foregroundStyle(Theme.muted)
                            .lineSpacing(8).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: 570, minHeight: 27, alignment: .leading)
                    }.multilineTextAlignment(.leading).contentShape(Rectangle())
                }.buttonStyle(.plain).onHover { hovered = $0 }.accessibilityHint("阅读简报")
                    .padding(.bottom, 12)
                ForEach(BriefStory.items.indices.dropFirst(), id: \.self) { index in
                    let story = BriefStory.items[index]
                    Button { workspace.open(article, paragraph: index) } label: {
                        HStack(spacing: 14) {
                            Text(story.topic).foregroundStyle(Theme.muted).offset(y: -1)
                            Text(story.title).font(prefs.briefFont(15, .medium)).offset(y: -1)
                            Spacer()
                            Image(systemName: "chevron.right").font(.system(size: 10)).foregroundStyle(Theme.muted)
                        }.frame(minHeight: 38.5).contentShape(Rectangle())
                    }.buttonStyle(.plain).multilineTextAlignment(.leading)
                }
            }.font(.system(size: 13))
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
                Text(story.title).font(prefs.briefFont(22 * style.scale, .bold))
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
