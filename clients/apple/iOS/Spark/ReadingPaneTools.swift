import SparkCore
import SparkMobile
import SwiftUI

struct ReadingLabels {
    let english: Bool
    func callAsFunction(_ chinese: String, _ translation: String) -> String { english ? translation : chinese }

    func language(_ value: Bilingual.Language) -> String {
        switch value {
        case .both: self("双语对照", "Bilingual")
        case .chinese: self(value.title, "Chinese")
        case .original: self(value.title, "Original")
        }
    }

    func peers(_ peers: ReadingPeers?) -> String {
        guard let peers else { return self("章节", "Chapters") }
        return self(peers.title, peers.kind == .podcast ? "Episodes" : peers.kind == .meeting ? "Event" : "Source")
    }
}

@propertyWrapper
struct ReadingLanguage: DynamicProperty {
    @Environment(\.locale) private var locale
    var wrappedValue: ReadingLabels { ReadingLabels(english: locale.language.languageCode == .english) }
}

/// A phone's context slides over the text. Keep the same scroll view underneath it.
struct ReadingDrawer<Panel: View>: ViewModifier {
    let open: Bool
    let close: () -> Void
    @ViewBuilder let panel: () -> Panel
    @ReadingLanguage private var label

    func body(content: Content) -> some View {
        content
            .accessibilityHidden(open)
            .allowsHitTesting(!open)
            .overlay(alignment: .trailing) {
                if open {
                    GeometryReader { proxy in
                        HStack(spacing: 0) {
                            Button(action: close) {
                                Color(red: 0.043, green: 0.063, blue: 0.118).opacity(0.30).contentShape(.rect)
                            }
                            .buttonStyle(.plain).accessibilityLabel(label("收起右栏", "Close sidebar")).accessibilityIdentifier("reader.drawer.close")
                            panel()
                                .frame(width: min(292, max(0, proxy.size.width - 50)))
                                .frame(maxHeight: .infinity, alignment: .top)
                                .background(Color.tone(.paper))
                                .overlay(alignment: .leading) { Color.tone(.rule).frame(width: 1) }
                        }
                        .accessibilityElement(children: .contain)
                        .accessibilityAddTraits(.isModal)
                        .accessibilityAction(.escape) { close() }
                    }
                }
            }
    }
}

/// Follow the shelf by default. Only an explicit earlier setting can narrow the text further.
struct ReaderTextLayout: ViewModifier {
    let style: ReadingStyle
    var paired = false
    @Environment(\.sparkForm) private var form
    @Environment(\.sparkMargin) private var margin

    func body(content: Content) -> some View {
        let inset = style.margin == ReadingStyle().margin ? margin : CGFloat(style.margin)
        let limit: CGFloat = switch form {
        case .phone: .infinity
        case .duo: SparkForm.duoColumnWidth
        case .pad: paired ? .infinity : SparkForm.padColumnWidth
        }
        content
            .frame(maxWidth: style.width == ReadingStyle().width ? .infinity : style.width)
            .padding(.horizontal, inset)
            .frame(maxWidth: limit)
    }
}

struct ReadingActions: View {
    let page: ReaderPage
    @Environment(\.sparkForm) private var form
    let whereabouts: Whereabouts?
    let style: () -> Void
    let contents: () -> Void
    let notes: () -> Void
    let words: () -> Void
    let citation: () -> Void
    @ReadingLanguage private var label

    var body: some View {
        ViewThatFits(in: .horizontal) {
            buttons(expanded: true).fixedSize(horizontal: true, vertical: false)
            buttons(expanded: false).fixedSize(horizontal: true, vertical: false)
            ScrollView(.horizontal) { buttons(expanded: false) }.fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: form == .pad ? 56 : 50)
        .overlay(alignment: .top) { Color.tone(.rule).frame(height: 1) }
    }

    private func buttons(expanded: Bool) -> some View {
        let item = page.state, star = item.starred == true, later = item.later == true
        return HStack(spacing: 8) {
            if expanded {
                Button(action: style) {
                    Text(verbatim: "Aa").font(.system(size: 18, weight: .semibold)).frame(width: 44, height: 44)
                }
                .foregroundStyle(Color.tone(.ink)).accessibilityLabel(label("阅读与外观", "Reading settings"))
                if let whereabouts {
                    Button(action: contents) {
                        Text(whereabouts.words).monospacedDigit().lineLimit(1).frame(minWidth: 44, minHeight: 44)
                    }
                    .foregroundStyle(Color.tone(.ink))
                    .accessibilityLabel(label("目录", "Contents")).accessibilityValue(whereabouts.words)
                }
            }
            Button { page.set(.starred, !star) } label: {
                Image(systemName: star ? "star.fill" : "star").font(.system(size: 19))
                    .frame(width: 44, height: 44).contentShape(.rect)
            }
            .foregroundStyle(star ? Color.sparkStar : Color.tone(.muted))
            .accessibilityLabel(star ? label("取消星标", "Unstar") : label("加星标", "Star"))
            .accessibilityAddTraits(star ? .isSelected : [])
            Button { page.set(.later, !later) } label: {
                Image(systemName: later ? "bookmark.fill" : "bookmark").font(.system(size: 19))
                    .frame(width: 44, height: 44).contentShape(.rect)
            }
            .foregroundStyle(Color.tone(later ? .accent : .muted))
            .accessibilityLabel(later ? label("从稍后再读移除", "Remove from Read Later") : label("稍后再读", "Read later"))
            .accessibilityAddTraits(later ? .isSelected : [])
            action(label("笔记", "Notes"), notes)
            if page.episodes?.offers[item.id]?.hasWords == true { action(label("查看原话", "Transcript"), words) }
            if whereabouts != nil, page.episodes != nil, !page.current.isEmpty { action(label("引用到复盘", "Cite in review"), citation) }
        }
        .font(.subheadline.weight(.medium)).buttonStyle(.plain)
    }

    private func action(_ title: String, _ perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Text(title).foregroundStyle(Color.tone(.accent)).frame(minWidth: 44, minHeight: 44).contentShape(.rect)
        }
    }
}

/// The reader supplies the exact block. The local library decides if it is eligible.
struct ReadingCitation: View {
    let page: ReaderPage
    let episodes: Episodes
    let revision: Int
    let paragraph: Int
    let section: ReadingSection
    let block: Int
    @ReadingLanguage private var label
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase

    var body: some View {
        NavigationStack {
            Group {
                if phase == .active, let access = episodes.citationAccess,
                   page.episodes === episodes, !page.isOver, page.document?.rev == revision, page.problem == nil {
                    ReadingCitationPicker(page: page, episodes: episodes, access: access, revision: revision,
                                          paragraph: paragraph, section: section, block: block)
                        .id(access)
                } else {
                    Note(text: label("原段已变化或不可用，请返回正文重新选择。", "Passage changed or unavailable. Select it again.")).padding()
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .navigationTitle(label("引用到复盘", "Cite in review"))
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(label("关闭", "Close")) { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}

/// A searchable sheet over the current passage. The draft bar still opens the full inline transcript.
struct ReadingTranscript: View {
    let page: ReaderPage
    let episodes: Episodes
    let start: Int?
    let passage: ReaderPage.Stand?
    let revision: Int?
    @Environment(\.look) private var look
    @State private var words: Transcript?
    @State private var isMissing = false
    @State private var query = ""
    @State private var match: Int?
    @State private var browsing = false

    private var isCurrent: Bool {
        !page.isOver && page.document?.rev == revision && revision != nil && page.episodes === episodes
    }
    @Environment(\.dismiss) private var dismiss
    @Environment(\.sparkMargin) private var margin
    @ReadingLanguage private var label

    var body: some View {
        NavigationStack {
            ScrollViewReader { reader in
                Group {
                    if !isCurrent {
                        Note(text: label("原段已变化或不可用。", "The passage changed or is unavailable."))
                    } else if let words {
                        if !browsing, let match, let passage { preview(words.parts[match], passage: passage) }
                        else { browse(words, reader: reader) }
                    }
                    else if isMissing { Note(text: label("文字记录没有读出来。", "No transcript available.")) }
                    else { ProgressView() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.tone(.paper))
                .navigationTitle(label("查看原话", "Transcript")).navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(label("关闭", "Close"), systemImage: "xmark") { dismiss() }.labelStyle(.iconOnly)
                    }
                }
                .task {
                    let result = await episodes.words(of: page.item.id)
                    guard !Task.isCancelled, isCurrent else { return }
                    guard let result, !result.parts.isEmpty else { isMissing = true; return }
                    match = locate(result)
                    words = result
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    /// A rewritten paragraph has no guaranteed offset in the original. Only highlight a unique verbatim match.
    private func locate(_ words: Transcript) -> Int? {
        if let start { return words.parts.indices.contains(start) ? start : nil }
        guard let passage else { return nil }
        let id = page.bilingual(in: passage.section)?.visible(passage.block, in: .original) ?? passage.block
        let blocks = page.shown(asSummary: page.isSummary(id, in: passage.section), in: .both)
        guard let block = blocks.first(where: { $0.id == id }),
              let passage = page.words(of: block.paragraph, in: passage.section) else { return nil }
        var result: Int?
        for i in words.parts.indices {
            let text = words.parts[i].text
            guard min(text.count, passage.count) >= 12, text.contains(passage) || passage.contains(text) else { continue }
            if result != nil { return nil }
            result = i
        }
        return result
    }

    private func preview(_ words: Transcript.Part, passage: ReaderPage.Stand) -> some View {
        let translated = page.bilingual(in: passage.section)?.visible(passage.block, in: .chinese)
        let blocks = page.shown(asSummary: page.isSummary(passage.block, in: passage.section), in: .both)
        let translation = translated.flatMap { id in blocks.first { $0.id == id } }
            .flatMap { page.bilingual(in: passage.section)?.body(of: $0)?.first }
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    if let speaker = words.speaker {
                        Text(verbatim: speaker)
                    }
                    if words.at > 0 { time(words.at) }
                }.font(.footnote).foregroundStyle(Color.tone(.muted))
                Text(verbatim: words.text).font(Font(look.words(.regular)))
                    .lineSpacing(look.lead).textSelection(.enabled).padding(.leading, 14)
                    .overlay(alignment: .leading) { Color.tone(.accent).frame(width: 2) }
                if let translation, case .paragraph(let words) = translation.kind {
                    Text(verbatim: ArticleText.plain(words)).font(.subheadline).foregroundStyle(Color.tone(.muted)).textSelection(.enabled)
                }
                Button(label("回到对应段落", "Return to passage"), systemImage: "arrow.right") {
                    guard isCurrent else { return }
                    page.go(to: passage.section, block: passage.block)
                    dismiss()
                }.buttonStyle(RoomyButton())
                Button(label("浏览完整文字记录", "Browse transcript")) { browsing = true }
                    .buttonStyle(RoomyButton())
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(margin)
        }
    }

    private func browse(_ words: Transcript, reader: ScrollViewProxy) -> some View {
        transcript(words)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: label("搜索原话或发言人", "Search transcript or speaker"))
            .task {
                guard let match, (try? await Task.sleep(for: .milliseconds(100))) != nil else { return }
                reader.scrollTo(match, anchor: .top)
            }
    }

    private func transcript(_ words: Transcript) -> some View {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let times = words.parts.contains { $0.at > 0 }
        let indices = words.parts.indices.filter { n in
            term.isEmpty || words.parts[n].text.localizedCaseInsensitiveContains(term) ||
                words.parts[n].speaker?.localizedCaseInsensitiveContains(term) == true
        }
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                Text(verbatim: words.origin.title + label("。可能有识别错误。", " · May contain transcription errors."))
                    .font(.footnote).foregroundStyle(Color.tone(.muted))
                if indices.isEmpty {
                    Text(label("没有找到匹配的原话。", "No matching transcript.")).foregroundStyle(Color.tone(.muted))
                }
                ForEach(indices, id: \.self) { n in
                    let part = words.parts[n]
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            if let speaker = part.speaker, !term.isEmpty || n == 0 || words.parts[n - 1].speaker != speaker {
                                Text(verbatim: speaker).font(.subheadline.weight(.semibold))
                            }
                            if part.at > 0 || n == 0 && times { time(part.at) }
                        }
                        Text(verbatim: part.text).font(Font(look.words(.regular))).lineSpacing(look.lead).textSelection(.enabled)
                    }
                    .foregroundStyle(Color.tone(.ink)).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 5)
                    .background(Color.tone(.accent).opacity(match == n ? 0.12 : 0), in: .rect(cornerRadius: 6))
                    .id(n)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).modifier(ReaderTextLayout(style: look.style)).padding(.vertical, margin).frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    @ViewBuilder private func time(_ seconds: Double) -> some View {
        let label = Duration.seconds(seconds).formatted(.time(pattern: seconds < 3600 ? .minuteSecond : .hourMinuteSecond))
        if let original = page.original, let host = original.host(), host == "youtube.com" || host.hasSuffix(".youtube.com"), original.query()?.contains("v=") == true {
            Link(label, destination: original.appending(queryItems: [URLQueryItem(name: "t", value: "\(Int(seconds))s")])).font(.meta).foregroundStyle(Color.tone(.accent)).frame(minHeight: 44)
        } else {
            Text(label).font(.meta).foregroundStyle(Color.tone(.muted))
        }
    }
}
