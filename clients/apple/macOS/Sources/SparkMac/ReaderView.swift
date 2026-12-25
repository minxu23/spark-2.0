import AppKit
import SwiftUI

struct ReaderView: View {
    let workspace: Workspace
    let article: Article
    let assistantName: String
    private var isBrief: Bool { article.id == "brief" }
    let allowRelated: Bool
    @Binding var textWidth: CGFloat
    @Binding var relatedHint: String
    @Environment(ReaderPreferences.self) private var prefs
    @Environment(\.colorScheme) private var scheme
    @State private var visibleParagraph: Int?
    @State private var showAccess = false

    private var style: ReaderPreferences.Layout { prefs.layout }
    private var suggestions: [Article] {
        guard !isBrief && allowRelated && style.related else { return [] }
        if article.id == "grid" {
            return ["clip", "note", "brief"].compactMap { id in workspace.articles.first { $0.id == id } }
        }
        let topics = [["grid", "clip", "brief"], ["reason", "paper"], ["diffusion", "grid"]]
        let related = topics.filter { $0.contains(article.id) }.flatMap { $0 }
        return workspace.articles.filter { $0.id != article.id && related.contains($0.id) }
    }

    var body: some View {
        let night = style.sheet == "深色" || (style.sheet == "跟随" && scheme == .dark)
        let paper = Color(nsColor: ReaderSurface.color(style.sheet, night: night, palette: prefs.palette))
        GeometryReader { geometry in
            let items = suggestions.map { PeriodicReview.Related(item: $0, reason: reason($0)) }
            let rail = ReaderRecommendations.railWidth(geometry.size.width, textWidth: style.width, count: items.count)
            let column = ReaderSurface.columnWidth(geometry.size.width, rail: rail)
            let placement = items.isEmpty ? "" : rail > 0 ? "推荐在右侧" : "推荐在文末"
            HStack(alignment: .top, spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: style.gap * style.size) {
                        header.padding(.top, ReaderSurface.topInset(column)).id(-1)
                        if isBrief {
                            ForEach(BriefStory.items.indices, id: \.self) { index in
                                BriefSection(workspace: workspace, index: index, assistantName: assistantName).id(index)
                            }
                            Divider()
                            Button("读完，返回今天 →") { workspace.finishBrief() }
                                .buttonStyle(.plain).foregroundStyle(prefs.accent)
                                .frame(maxWidth: .infinity, alignment: .trailing)
                        } else {
                            ForEach(article.sections.indices, id: \.self) { index in
                                VStack(alignment: .leading, spacing: 18) {
                                    if article.id == "grid" && (index == 1 || index == 3) {
                                        heading(index == 1 ? "从一只机柜看起" : "时间也是一种成本", size: 22)
                                            .padding(.top, 16.5)
                                    }
                                    let section = article.sections[index]
                                    if workspace.isLocal, let title = Article.localHeading(section) {
                                        heading(title.title, size: title.level <= 2 ? 22 : 19)
                                    } else {
                                        ReadingParagraph(text: section, style: style,
                                            highlight: article.id == "grid" && index == 1 ? "每次推理消耗的电力减少，并不能直接推导出整座机房的用电量下降。" : nil,
                                            markdown: workspace.isLocal)
                                            .background(workspace.route.paragraph == index ? Theme.mark : Color.clear)
                                    }
                                }.id(index)
                            }
                        }
                        if article.id.hasPrefix("report-") {
                            Divider()
                            heading("引用资料", size: 22)
                            ForEach(workspace.reportSources[article.id] ?? []) { source in
                                Button(source.title) { workspace.open(source) }.buttonStyle(.link)
                            }
                        }
                        if rail == 0 && !items.isEmpty {
                            Divider()
                            ReaderRecommendations(workspace: workspace, items: items)
                        }
                    }
                    .scrollTargetLayout()
                    .textSelection(.enabled)
                    .frame(maxWidth: style.width, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { textWidth = $0 }
                    .padding(.horizontal, ReaderSurface.horizontalInset(column))
                    .padding(.bottom, 180)
                    .frame(maxWidth: .infinity)
                }
                .scrollPosition(id: $visibleParagraph, anchor: .top)
                .onScrollPhaseChange { old, new, context in
                    guard new == .idle, old == .interacting || old == .decelerating else { return }
                    if isBrief {
                        if let visibleParagraph { workspace.readPositions[article.id] = visibleParagraph }
                        return
                    }
                    let geometry = context.geometry
                    let offset = max(0, geometry.contentOffset.y)
                    let extent = max(1, geometry.contentSize.height - geometry.containerSize.height)
                    workspace.recordReading(article, paragraph: visibleParagraph ?? -1,
                                            percent: offset >= extent - 1 ? 100 : Int(offset / extent * 100))
                }
                .scrollIndicators(.never)
                .frame(width: column, height: geometry.size.height)
                if rail > 0 {
                    ReaderRecommendations(workspace: workspace, items: items)
                        .rail(width: rail, height: geometry.size.height, topInset: ReaderSurface.topInset(column))
                        .background(paper)
                }
            }
            .frame(maxWidth: .infinity)
            .onChange(of: placement, initial: true) { _, hint in relatedHint = hint }
        }
        .background(paper)
        .foregroundStyle(Theme.ink)
        .environment(\.colorScheme, night ? .dark : .light)
        .onAppear {
            visibleParagraph = workspace.route.paragraph ?? workspace.readPositions[article.id] ?? -1
        }
        .onChange(of: workspace.route.paragraph) { _, target in
            if let target { visibleParagraph = target }
        }
        .onChange(of: visibleParagraph) { _, value in
            if let value {
                if workspace.selected?.id == article.id { workspace.location = value }
            }
        }
    }

    private func heading(_ value: String, size: Double) -> some View {
        Text(value)
            .font(style.heading == "system" ? .system(size: size * style.scale) :
                    .custom(style.heading, fixedSize: size * style.scale))
            .fontWeight(.bold)
            .tracking(size == 34 ? -1 : 0)
            .headingInk(style.heading, color: style.tinted ? prefs.accent : Theme.ink)
            .frame(minHeight: size * style.scale * (size == 34 ? 1.42 : 1.55))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Text(article.place + " · " + article.ownership).foregroundStyle(Theme.muted)
                MaterialButton(workspace: workspace, article: article)
                if article.place == "Spark Team" {
                    Button("共享权限") { showAccess = true }.buttonStyle(.plain).foregroundStyle(prefs.accent)
                        .popover(isPresented: $showAccess) {
                            VStack(alignment: .leading, spacing: 10) {
                                Text(article.place + " · " + article.ownership).font(.headline)
                                Text("内置示例资料。未连接服务器，不会发出共享邀请。")
                            }.padding(18)
                        }
                }
            }.frame(minHeight: 30)
            Text(isBrief ? "今日简报　 /　 12 月 15 日" : "\(article.source)　/　\(article.kind)").font(.system(size: 12, weight: .semibold))
                .tracking(1.2).foregroundStyle(prefs.accent)
            if isBrief {
                Text(article.title).font(prefs.briefFont(34 * style.scale, .bold)).tracking(-1)
                    .headingInk(prefs.briefHeading, color: style.tinted ? prefs.accent : Theme.ink)
                    .frame(minHeight: 34 * style.scale * 1.42).accessibilityAddTraits(.isHeader)
                Text(BriefStory.duration + "　 ·　 示例资料").foregroundStyle(Theme.muted).padding(.top, -3)
                ReadingParagraph(text: BriefStory.introduction, style: style).padding(.vertical, 7)
            } else {
                heading(article.title, size: 34)
                Text(article.modified != nil ? article.dateLabel + " 更新　·　本机资料" : article.id == "grid" ? "2026 年 12 月 15 日　 ·　 示例材料" : "示例资料").foregroundStyle(Theme.muted).padding(.top, -3)
                if !article.tags.isEmpty {
                    Text(article.tags.map { "#" + $0 }.joined(separator: "  ")).font(.system(size: 13))
                        .foregroundStyle(Theme.muted).lineLimit(3)
                }
                if !article.parts.isEmpty {
                    HStack(spacing: 18) {
                        ForEach(article.parts, id: \.index) { part in
                            Button(part.label) { visibleParagraph = part.index }.buttonStyle(.link)
                        }
                    }
                }
                Divider().padding(.vertical, 16)
                if article.modified == nil { ReadingParagraph(text: article.summary, style: style) }
                else if article.sections.isEmpty { Text("空白笔记").foregroundStyle(Theme.muted) }
            }
        }
    }

    private func reason(_ item: Article) -> String {
        guard article.id == "grid" else { return item.summary }
        switch item.id {
        case "clip": return "从机房向外看，电网接入周期如何影响选址。"
        case "note": return "对照你记下的单次用电量与全年请求总量。"
        case "brief": return "从芯片效率到供电容量，回顾三个变化。"
        default: return item.summary
        }
    }
}

enum ReaderSurface {
    static func paper(_ sheet: String, night: Bool, palette: AppPalette = .cloud) -> String {
        if night { return "#202227" }
        switch sheet {
        case "跟随": return palette.hex(palette.paper)
        case "纯白": return "#FFFFFF"
        case "暖纸": return "#F5E8CF"
        default: return "#F0EEE9"
        }
    }

    static func color(_ sheet: String, night: Bool, palette: AppPalette = .cloud) -> NSColor {
        let rgb = UInt32(paper(sheet, night: night, palette: palette).dropFirst(), radix: 16) ?? 0xF0EEE9
        return NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255,
                       green: CGFloat((rgb >> 8) & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }

    static func horizontalInset(_ column: CGFloat) -> CGFloat {
        column >= 720 ? 44 : column > 540 ? 35 : 19
    }

    static func topInset(_ column: CGFloat) -> CGFloat {
        column > 540 ? 44 : 26
    }

    /// 正文栏占满推荐以外的宽度，推荐因此贴住窗口右边。文字宽度由正文自己限制。
    static func columnWidth(_ available: CGFloat, rail: CGFloat) -> CGFloat {
        available - rail
    }
}

struct ReaderRecommendations: View {
    let workspace: Workspace
    let items: [PeriodicReview.Related]
    @Environment(ReaderPreferences.self) private var prefs

    static func fitsBesideArticle(_ available: CGFloat, textWidth: CGFloat) -> Bool {
        available >= textWidth + 354
    }

    static func sideWidth(_ available: CGFloat, textWidth: CGFloat) -> CGFloat {
        min(310, available - textWidth - 88)
    }

    static func railWidth(_ available: CGFloat, textWidth: CGFloat, count: Int) -> CGFloat {
        guard count > 0, fitsBesideArticle(available, textWidth: textWidth) else { return 0 }
        return sideWidth(available, textWidth: textWidth)
    }

    func rail(width: CGFloat, height: CGFloat, topInset: CGFloat) -> some View {
        ScrollView {
            self.padding(.leading, 25).padding(.trailing, 28)
                .padding(.vertical, topInset)
        }
        .scrollIndicators(.never)
        .frame(width: width, height: height)
        .scrollContentBackground(.hidden)
        .overlay(alignment: .leading) { Rectangle().fill(Theme.rule).frame(width: 1) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("相关阅读").font(.system(size: 16, weight: .bold)).tracking(0.48)
                Spacer()
                Button("收起相关阅读", systemImage: "xmark") { prefs.layout.related = false }
                    .buttonStyle(.plain).labelStyle(.iconOnly)
            }
            ForEach(items) { entry in
                let item = entry.item
                let saved = workspace.later.contains(item.id)
                ZStack(alignment: .topTrailing) {
                    Button { workspace.open(item) } label: {
                        VStack(alignment: .leading, spacing: 7) {
                            Text(item.kind + "　·　" + item.source).font(.system(size: 12)).foregroundStyle(prefs.accent).padding(.trailing, 25).frame(minHeight: 20.4)
                            Text(item.title).font(.system(size: 15, weight: .bold)).lineSpacing(5).frame(minHeight: 23.25)
                            Text(entry.reason).font(.system(size: 13)).foregroundStyle(Theme.muted)
                                .lineSpacing(6).lineLimit(2).frame(minHeight: 22).offset(y: 3)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
                    }.buttonStyle(.plain)
                    Button {
                        workspace.toggleFlag(item, star: false)
                    } label: {
                        Image(systemName: saved ? "bookmark.fill" : "bookmark")
                            .foregroundStyle(saved ? prefs.signal : Theme.muted).frame(width: 26, height: 26)
                    }.buttonStyle(.plain).accessibilityLabel((saved ? "移出稍后再读，" : "稍后再读，") + item.title)
                }.padding(.vertical, 5).offset(y: 4)
                if item.id != items.last?.id { Divider() }
            }
        }
        // 系统语言里繁体排在简体前面时，标点会居中。这里只设 locale 没有效果。
        .typesettingLanguage(.init(languageCode: .chinese, script: .hanSimplified))
    }
}
