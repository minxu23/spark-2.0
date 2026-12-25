import SparkCore
import SparkMobile
import SwiftUI

/// Under the title of an article of this phone: what can be done with it, how far that is, and why it failed.
struct EpisodeBar: View {
    let page: ReaderPage
    let episodes: Episodes
    @State private var choosing = false
    @State private var listening = false
    @State private var translating = false
    @State private var guiding = false
    /// What to do once a model is chosen.
    @State private var wish: (() -> Void)?

    private var id: String { page.item.id }
    private var title: String { page.document?.title ?? page.item.title }

    var body: some View {
        // Not a group: an empty one would not run its task, which finds out what to show.
        VStack(alignment: .leading, spacing: 0) {
            if let job = episodes.job(id), job.isOpen {
                HStack(spacing: 10) {
                    if job.state == .running { ProgressView() }
                    Text(simplified: job.words).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button("停止") { episodes.remove(id) }.buttonStyle(RoomyButton())
                }
                .font(.callout).foregroundStyle(Color.tone(.muted))
            } else if let offer = episodes.offers[id] {
                let failed = episodes.job(id).flatMap { $0.state == .failed ? $0 : nil }
                if let failed {
                    let listens = failed.isWordless && offer.hasAudio && Listener.isPossible
                    Note(text: failed.words, action: listens ? ("转写", { listening = true }) : ("重试", { withModel { episodes.retry(id) } }))
                }
                if offer.writer == nil, offer.kind == .audio, failed == nil {
                    if Listener.isPossible { Button("转写并整理") { listening = true }.buttonStyle(RoomyButton()).font(.callout) } else {
                        Note(text: "这一期只有音频。这台设备不能在本机转写：需要 iOS 26 或更新的系统，而且部分机型不支持。")
                    }
                }
                HStack(spacing: 18) {
                    if offer.writer == nil, offer.canSum, offer.kind != .audio, failed == nil || failed?.work == .translation {
                        Button(offer.isPaper ? "写导读" : offer.kind == .article ? "写小结" : "整理") {
                            // A whole paper costs far more than an article.
                            withModel { if offer.isPaper { guiding = true } else { episodes.start(id, title: title) } }
                        }
                    }
                    if offer.canTranslate, failed?.work != .translation {
                        Button(page.bilingual == nil ? "翻译成中文" : "补上译文") { withModel { translating = true } }
                    }
                }
                .buttonStyle(RoomyButton()).font(.callout)
            }
        }
        .task(id: page.document?.rev) { await episodes.look(id) }
        .modifier(ListenQuestion(shown: $listening, offer: episodes.offers[id]) { language in
            episodes.start(id, title: title, listens: language)
        })
        .confirmationDialog("翻译这一篇？", isPresented: $translating, titleVisibility: .visible) {
            Button("翻译") { episodes.translate(id, title: title) }
        } message: {
            Text("还没有译文的 \(episodes.offers[id]?.untranslated ?? 0) 段会分批发给 \(episodes.assistant.choice?.model ?? "模型")，可能产生费用。译文写在每段原文下面，原文不变。")
        }
        .confirmationDialog("写这篇论文的导读？", isPresented: $guiding, titleVisibility: .visible) {
            Button("写导读") { episodes.start(id, title: title) }
        } message: {
            Text("论文全文会发给 \(episodes.assistant.choice?.model ?? "模型")，可能产生费用。导读写在正文前面，正文不变。")
        }
        // The next question can only come once the sheet is gone.
        .sheet(isPresented: $choosing) {
            if episodes.assistant.choice != nil { wish?() }
            wish = nil
        } content: { ModelSheet(assistant: episodes.assistant) {} }
    }

    private func withModel(_ start: @escaping () -> Void) {
        if episodes.assistant.choice != nil { start() } else { (wish, choosing) = (start, true) }
    }
}

/// Asks before the audio of an episode is loaded, and what language to listen for.
struct ListenQuestion: ViewModifier {
    @Binding var shown: Bool
    let offer: Episodes.Offer?
    let start: (String) -> Void

    func body(content: Content) -> some View {
        content.confirmationDialog("下载音频并转写？", isPresented: $shown, titleVisibility: .visible) {
            ForEach(languages, id: \.code) { language in Button("按\(language.name)转写") { start(language.code) } }
        } message: { Text(message) }
    }

    private var languages: [(code: String, name: String)] {
        let all = [("zh", "中文"), ("en", "英语")], isChinese = offer?.language.hasPrefix("zh") == true
        return isChinese ? all : all.reversed()
    }

    private var message: String {
        let size = (offer?.seconds ?? 0) / 60
        return (size > 0 ? "音频大约 \(size) MB，" : "") + "转写在这台设备上完成，写好后删除音频。选过模型的话，接着写小结和整理稿。"
    }
}

/// More to do with an article that has its summary, for the menu of the page.
struct EpisodeActions: View {
    let page: ReaderPage
    let episodes: Episodes
    let showWords: () -> Void
    let listen: () -> Void
    let again: () -> Void

    var body: some View {
        if let offer = episodes.offers[page.item.id] {
            if offer.hasWords { Button("文字记录", action: showWords) }
            // The words may be in the wrong language, or not those of the episode.
            if offer.hasWords, offer.hasAudio, Listener.isPossible, episodes.job(page.item.id)?.isOpen != true { Button("重新转写…", action: listen) }
            if offer.writer != nil, offer.canSum, episodes.assistant.choice != nil, episodes.job(page.item.id)?.isOpen != true {
                Button(offer.isPaper ? "重新写导读" : offer.kind == .article ? "重新写小结" : "重新整理", action: again)
            }
        }
    }
}

/// What was said, with its times.
struct WordsOfEpisode: View {
    let id: String
    let episodes: Episodes
    /// Of the video, for its times.
    let original: URL?
    /// The part to open at.
    var start: Int?
    @State private var words: Transcript?
    @State private var isMissing = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollViewReader { reader in
                List {
                    if let words {
                        Text(simplified: words.origin.title + "。可能有识别错误。").font(.meta).foregroundStyle(Color.tone(.muted)).plainRow()
                        ForEach(Array(words.parts.enumerated()), id: \.offset) { place, part in
                            VStack(alignment: .leading, spacing: 5) {
                                if let speaker = part.speaker, place == 0 || words.parts[place - 1].speaker != speaker { Text(verbatim: speaker).font(.callout).fontWeight(.medium) }
                                if part.at > 0 || place == 0 && words.parts.contains(where: { $0.at > 0 }) { time(part.at) }
                                Text(verbatim: part.text).textSelection(.enabled)
                            }
                            .foregroundStyle(Color.tone(.ink)).frame(maxWidth: .infinity, alignment: .leading).plainRow().id(place)
                        }
                    } else if isMissing { Note(text: "文字记录没有读出来。").plainRow() } else { ProgressView().frame(maxWidth: .infinity).plainRow() }
                }
                .listStyle(.plain).scrollContentBackground(.hidden).background(Color.tone(.paper))
                .navigationTitle("文字记录").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
                .task {
                    words = await episodes.words(of: id)
                    isMissing = words == nil
                    guard let start, (try? await Task.sleep(for: .milliseconds(100))) != nil else { return }
                    reader.scrollTo(start, anchor: .top)
                }
            }
        }
    }

    @ViewBuilder private func time(_ seconds: Double) -> some View {
        let label = Duration.seconds(seconds).formatted(.time(pattern: seconds < 3600 ? .minuteSecond : .hourMinuteSecond))
        if let original, original.host()?.hasSuffix("youtube.com") == true, original.query()?.contains("v=") == true {
            Link(label, destination: original.appending(queryItems: [URLQueryItem(name: "t", value: "\(Int(seconds))s")])).font(.meta).foregroundStyle(Color.tone(.accent)).frame(minHeight: 44)
        } else {
            Text(label).font(.meta).foregroundStyle(Color.tone(.muted))
        }
    }
}

/// One line on 「今天」 while summaries are being written or when they stopped.
struct EpisodeStatus: View {
    let episodes: Episodes
    @State private var showing = false

    var body: some View {
        // Around it, because the last job may end while the page is open.
        VStack(spacing: 0) { if let words { line(words) } }
            .sheet(isPresented: $showing) {
                NavigationStack { JobsView(episodes: episodes).toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { showing = false } } } }
            }
    }

    private func line(_ words: String) -> some View {
            Button { showing = true } label: {
                HStack(spacing: 8) {
                    if episodes.isWorking { ProgressView().controlSize(.small) }
                    Text(simplified: words).lineLimit(2).multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").imageScale(.small).accessibilityHidden(true)
                }
                .font(.meta).foregroundStyle(Color.tone(episodes.halt == nil ? .muted : .warm)).frame(minHeight: 44).contentShape(.rect)
            }
            .buttonStyle(.plain).accessibilityHint("打开整理任务")
    }

    private var words: String? {
        if let halt = episodes.halt { return halt }
        guard let first = episodes.running ?? episodes.open.first else { return nil }
        return first.words + "：" + first.title + (episodes.open.count > 1 ? "，还有 \(episodes.open.count - 1) 篇" : "")
    }
}

/// 「整理任务」: what is being worked on, what waits and what came of the rest.
struct JobsView: View {
    let episodes: Episodes
    @State private var listening: Episodes.Job?
    @State private var opened: ReaderPage?

    var body: some View {
        List {
            if let halt = episodes.halt { Note(text: halt, action: ("继续", episodes.goOn)).plainRow() }
            if episodes.jobs.isEmpty { Note(text: "还没有整理任务。打开一篇节目或文章，点「整理」「写小结」或「翻译成中文」，也可以在「复盘」里写一篇。").plainRow() }
            ForEach(episodes.jobs.filter(\.isOpen) + episodes.jobs.filter { !$0.isOpen }.reversed()) { job in
                VStack(alignment: .leading, spacing: 5) {
                    Button { opened = episodes.page(of: job) } label: {
                        Text(verbatim: job.title).font(.rowTitle).foregroundStyle(Color.tone(.ink)).multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                    }
                    .disabled(!job.hasPage)
                    .buttonStyle(.plain).accessibilityHint("打开这一篇")
                    HStack(spacing: 8) {
                        if job.state == .running { ProgressView().controlSize(.small) }
                        Text(simplified: job.words + (job.isOpen ? "" : "，" + job.changed.formatted(.relative(presentation: .named))))
                            .font(.meta).foregroundStyle(Color.tone(job.state == .failed ? .warm : .muted))
                    }
                    if job.state == .failed, job.isWordless, Listener.isPossible, episodes.offers[job.id]?.hasAudio == true {
                        Button("转写") { listening = job }.buttonStyle(RoomyButton()).font(.callout)
                    } else if job.state == .failed { Button("重试") { episodes.retry(job.id) }.buttonStyle(RoomyButton()).font(.callout) }
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).plainRow()
                .swipeActions { Button(job.isOpen ? "停止" : "移除", role: .destructive) { episodes.remove(job.id) } }
                .contextMenu { Button(job.isOpen ? "停止" : "移除", role: .destructive) { episodes.remove(job.id) } }
            }
        }
        .listStyle(.plain).scrollContentBackground(.hidden).background(Color.tone(.paper))
        .navigationDestination(item: $opened) { ReaderView(page: $0) }
        .navigationTitle("整理任务").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if episodes.jobs.contains(where: { !$0.isOpen }) { ToolbarItem(placement: .topBarTrailing) { Button("清除已结束的", action: episodes.clearDone) } }
        }
        .task {
            episodes.resume()
            for job in episodes.jobs where job.isWordless && episodes.offers[job.id] == nil { await episodes.look(job.id) }
        }
        .modifier(ListenQuestion(shown: Binding(get: { listening != nil }, set: { if !$0 { listening = nil } }), offer: listening.flatMap { episodes.offers[$0.id] }) { [listening] language in
            if let listening { episodes.start(listening.id, title: listening.title, listens: language) }
        })
    }
}
