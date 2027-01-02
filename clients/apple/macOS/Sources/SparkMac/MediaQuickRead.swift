import SwiftUI

@MainActor
struct MediaQuickRead: View {
    let ws: Workspace
    let item: Article

    private var isPodcast: Bool { item.kind == "播客" }
    private var source: String {
        let name = isPodcast ? item.showName : item.edition
        return name.isEmpty ? item.sourceWord : name
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(isPodcast ? "单集速读" : "演讲详情").font(.headline)
                Spacer()
                Button("关闭", systemImage: "xmark", action: close)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .keyboardShortcut(.cancelAction)
                    .help("关闭")
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 15)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    header
                    summary
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(24)
            }
            Divider()
            actions
                .padding(.horizontal, 24)
                .padding(.vertical, 14)
        }
        .frame(minWidth: 640, idealWidth: 720, maxWidth: 760,
               minHeight: 340, idealHeight: 550, maxHeight: 700)
        .foregroundStyle(Theme.ink)
        .background(Theme.paper)
        .tint(Theme.accent)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            cover
                .frame(width: 88, height: 88)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 7) {
                if !source.isEmpty {
                    Text(source).font(.subheadline).foregroundStyle(Theme.accent)
                }
                Text(item.title)
                    .font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                if !metadata.isEmpty {
                    Text(metadata).font(.subheadline).foregroundStyle(Theme.muted)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private var cover: some View {
        if isPodcast {
            ShowArt(ws: ws, name: source, episodes: [item], permanent: true)
        } else {
            MeetingCover(item: item, title: ws.catalog.meetingTitle(item.seriesName),
                         permanent: true, catalog: ws.catalog)
        }
    }

    private var metadata: String {
        let date = isPodcast ? item.podcastDate : item.meta.eventDate
        let dateText = date?.formatted(.dateTime.year().month().day()
            .locale(Locale(identifier: "zh_CN"))) ?? ""
        let duration = item.meta.seconds
        let length = duration >= 60 ? "\(duration / 60) 分钟" : duration > 0 ? "\(duration) 秒" : ""
        let order = item.meta.agendaOrder.flatMap { $0 > 0 ? "第 \($0) 篇" : nil } ?? ""
        return [dateText, item.meta.speaker, isPodcast ? item.meta.subject : item.meta.format, length,
                isPodcast ? "" : order]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    private var summary: some View {
        let text = savedSummary
        let excerpt = item.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(alignment: .leading, spacing: 10) {
            Text(text != nil ? (isPodcast ? "本期小结" : "演讲小结") : "内容摘录")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            if let text {
                VStack(alignment: .leading, spacing: 10) {
                    let blocks = Self.displayLines(text)
                    ForEach(blocks.indices, id: \.self) { index in
                        summaryBlock(blocks[index])
                    }
                }
            } else if !excerpt.isEmpty && excerpt != item.title {
                Text(excerpt).lineSpacing(4).textSelection(.enabled)
            } else {
                Text("暂无小结或摘录。").foregroundStyle(Theme.muted)
            }
        }
    }

    private func summaryBlock(_ block: String) -> some View {
        let heading = Article.localHeading(block)
        let content = heading?.title ?? block
        var formatted = (try? AttributedString(markdown: content,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(content)
        formatted.link = nil
        return Text(formatted)
            .font(heading == nil ? .body : .headline)
            .lineSpacing(4)
            .textSelection(.enabled)
    }

    private var savedSummary: String? {
        // A separate legacy note can contain a full summary without a dedicated heading.
        for document in item.documents where document.tab == "note" || document.label == "小结" {
            if let text = Self.summarySection(in: document.markdown) { return text }
            if let text = Self.legacyNote(document.markdown) { return text }
        }
        for document in item.documents {
            if let text = Self.summarySection(in: document.markdown) { return text }
        }
        return nil
    }

    static func displayLines(_ text: String) -> [String] {
        text.components(separatedBy: .newlines).compactMap { line in
            let clean = line.trimmingCharacters(in: .whitespaces)
            if clean.isEmpty { return nil }
            if clean.hasPrefix("- ") { return "•  " + clean.dropFirst(2) }
            if clean.hasPrefix("> ") { return String(clean.dropFirst(2)) }
            return clean
        }
    }

    static func legacyNote(_ text: String) -> String? {
        var lines = text.components(separatedBy: .newlines)[...]
        if lines.first == "---" {
            guard let end = lines.dropFirst().firstIndex(of: "---") else { return nil }
            lines = lines.suffix(from: end + 1)
        }
        let body = lines.drop { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            return t.isEmpty || t.hasPrefix("# ") || t.hasPrefix("- 发布时间") || t.hasPrefix("- 收录时间")
        }.prefix { line in
            guard let heading = Article.localHeading(line) else { return true }
            return !["分段", "章节", "整理稿", "演讲稿", "文字记录", "原文"].contains(heading.title)
        }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return body.isEmpty ? nil : body
    }

    nonisolated static func summarySection(in markdown: String) -> String? {
        let lines = markdown.components(separatedBy: .newlines)
        let titles: Set<String> = ["单集小结", "本期小结", "演讲小结", "议题小结", "小结", "摘要", "核心结论", "大会总结"]
        for (index, line) in lines.enumerated() {
            guard let heading = Article.localHeading(line) else { continue }
            let title = heading.title.trimmingCharacters(in: .whitespaces)
            let isSummary = titles.contains(title)
                || (title.hasPrefix("内容摘要") && !title.contains("原文摘录"))
            guard isSummary else { continue }
            let section = lines.dropFirst(index + 1).prefix { line in
                guard let next = Article.localHeading(line) else { return true }
                return next.level > heading.level
            }
            let text = section.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { return text }
        }
        return nil
    }

    private var actions: some View {
        let saved = ws.later.contains(item.id)
        let starred = ws.stars.contains(item.id)
        return HStack(spacing: 10) {
            Button(saved ? "移出稍后再读" : "稍后再读",
                   systemImage: saved ? "bookmark.fill" : "bookmark") {
                ws.toggleFlag(item, star: false)
            }
            Button(starred ? "取消星标" : "星标", systemImage: starred ? "star.fill" : "star") {
                ws.toggleFlag(item, star: true)
            }
            Spacer()
            if let next = ws.catalog.nextPreview(in: ws) {
                Button(isPodcast ? "下一期" : "下一篇", systemImage: "chevron.right") {
                    if ws.catalog.nextPreview(in: ws)?.id == next.id { ws.catalog.quickReadID = next.id }
                }.help(next.title)
            }
            Button("阅读全文", systemImage: "arrow.right") {
                close()
                ws.open(item)
            }
            .buttonStyle(.borderedProminent)
        }
        .buttonStyle(.bordered)
    }

    private func close() {
        ws.catalog.quickReadID = nil
    }
}
