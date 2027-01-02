import SwiftUI

/// What an address turned out to be, before it becomes a subscription.
struct FeedCheck: Equatable, Sendable {
    var url: URL
    var format: String
    var title = "", latest = "", published = ""
    var count = 0
    var hasAudio = false
    /// The feed that was read, where the address that was typed names the channel in another way.
    var resolved: URL?

    /// Two short facts under the name.
    var facts: String {
        if format == "article" { return "网站栏目，按页面里的链接检查更新" }
        let day = FeedParser.Entry.publicationInstant(published)?.formatted(.dateTime.month().day()) ?? ""
        return ["共\(count)\(hasAudio || format == "youtube" ? "期" : "篇")", latest.isEmpty ? "" : "最新：" + latest, day].filter { !$0.isEmpty }.joined(separator: "，")
    }

    typealias Fetch = @Sendable (URL) async throws -> Data

    /// The address as typed, with https:// where nothing stands before the name.
    static func address(_ text: String) -> URL? {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty, let url = URL(string: typed.contains("://") ? typed : "https://" + typed), LocalTasks.valid(url) else { return nil }
        return url
    }

    /// Reads the address once, and the feed that the page names.
    static func read(_ url: URL, fetch: Fetch = { try await LocalTasks.fetch($0) }) async throws -> FeedCheck {
        if YouTubeGate.handles(url) {
            let isFeed = url.path == "/feeds/videos.xml"
            var feed = url
            if !isFeed {
                if let direct = try? FeedSource.youtubeFeed(url) { feed = direct }
                else { feed = try FeedSource.youtubeFeed(url, html: String(decoding: try await fetch(url), as: UTF8.self)) }
            }
            var result = try found(try await fetch(feed), from: feed, as: url, format: "youtube")
            result.resolved = feed
            return result
        }
        let data = try await fetch(url)
        if let feed = try? found(data, from: url, as: url, format: "rss") { return feed }
        let page = String(decoding: data.prefix(400_000), as: UTF8.self)
        if let feed = announced(in: page, at: url), let data = try? await fetch(feed), let found = try? found(data, from: feed, as: feed, format: "rss") {
            return found
        }
        guard page.localizedCaseInsensitiveContains("<html") else { throw LibraryWriter.Failure("这个地址不是订阅，也不是网页。") }
        return FeedCheck(url: url, format: "article", title: title(page))
    }

    private static func found(_ data: Data, from feed: URL, as url: URL, format: String) throws -> FeedCheck {
        let entries = FeedParser.Entry.newestFirst(try FeedParser().parse(data, source: feed))
        let text = String(decoding: data.prefix(60_000), as: UTF8.self)
        let head = text.firstMatch(of: /<(?:item|entry)[\s>]/).map { String(text[..<$0.range.lowerBound]) } ?? text
        return FeedCheck(url: url, format: format, title: title(head), latest: entries.first?.title ?? "", published: entries.first?.published ?? "",
                         count: entries.count, hasAudio: entries.contains { !$0.enclosure.isEmpty && !$0.enclosureType.hasPrefix("image/") })
    }

    /// The feed that a page names in its head.
    static func announced(in page: String, at url: URL) -> URL? {
        for match in page.matches(of: /(?i)<link\b[^>]*>/) {
            let tag = String(match.0)
            guard tag.contains(/(?i)type\s*=\s*["']?application\/(?:rss|atom)\+xml/),
                  let href = tag.firstMatch(of: /(?i)\bhref\s*=\s*["']([^"']+)["']/)?.1,
                  let feed = URL(string: String(href).replacing("&amp;", with: "&"), relativeTo: url)?.absoluteURL, LocalTasks.valid(feed) else { continue }
            return feed
        }
        return nil
    }

    static func title(_ text: String) -> String {
        guard let raw = text.firstMatch(of: /(?is)<title[^>]*>\s*(?:<!\[CDATA\[)?(.*?)(?:\]\]>)?\s*<\/title>/)?.1 else { return "" }
        var words = String(raw)
        for (code, sign) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&#039;", "'"), ("&apos;", "'"), ("&amp;", "&")] {
            words = words.replacing(code, with: sign)
        }
        return String(words.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(120))
    }
}

/// 添加订阅: the address is checked first, then the subscription gets its category and how often it is read.
struct FeedForm: View {
    let jobs: LibraryJobs
    /// Opens the list of subscriptions. Nil where the form stands on that list.
    var manage: (() -> Void)?
    let done: () -> Void
    @State private var address = ""
    @State private var found: FeedCheck?
    @State private var checking: Task<Void, Never>?
    @State private var name = ""
    @State private var group = ""
    @State private var kind = "信息"
    @State private var format = "rss"
    @State private var host = ""
    @State private var minutes = 1440
    @State private var captions = false
    @State private var more = false
    @State private var message = ""
    /// The check failed, and the person adds the address as it is.
    @State private var unchecked = false

    private var url: URL? { FeedCheck.address(address) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .bottom, spacing: 10) {
                        InvestmentLabelled("地址") {
                            TextField("地址", text: $address, prompt: Text("网站、播客或 RSS 地址")).textFieldStyle(.roundedBorder).labelsHidden()
                                .onSubmit(check).accessibilityIdentifier("feed.address")
                        }
                        if checking == nil { PageButton("检查", action: check).disabled(url == nil).accessibilityIdentifier("feed.check") }
                        else { ProgressView().controlSize(.small); Button("停止") { checking?.cancel() } }
                    }
                    notes
                    if found != nil || unchecked { details }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 12)
            }
            if !message.isEmpty {
                HStack {
                    Text(message).foregroundStyle(Theme.gold).textSelection(.enabled)
                    if found == nil, !unchecked, url != nil { Button("不检查，直接填写") { unchecked = true; message = "" }.buttonStyle(.link) }
                }
            }
            HStack {
                if let manage { Button("管理订阅…", action: manage).buttonStyle(.link) }
                if !jobs.canEditSources { Text("正在收录或整理，结束后可以添加。").font(.callout).foregroundStyle(Theme.muted) }
                Spacer()
                PageButton("添加", action: add).keyboardShortcut(.return, modifiers: .command)
                    .disabled(found == nil && !unchecked || !jobs.canEditSources || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("feed.add")
            }
        }
        .onChange(of: address) {
            checking?.cancel()
            (found, unchecked, message) = (nil, false, "")
        }
        .onDisappear { checking?.cancel() }
    }

    @ViewBuilder private var notes: some View {
        let typed = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines))
        if typed?.user != nil || typed?.password != nil {
            Text("不支持在地址里写用户名和密码。请到节目网站复制带密钥的私人订阅地址。").font(.callout).foregroundStyle(Theme.gold)
        } else if let url, format == "rss", Subscription.looksPrivate(url) {
            Text("这是带密钥的私人订阅。地址只保存在这台 Mac 的订阅设置里，笔记里不写音频地址。").font(.callout).foregroundStyle(Theme.muted)
        }
    }

    @ViewBuilder private var details: some View {
        let isVideo = format == "youtube"
        if let found {
            VStack(alignment: .leading, spacing: 3) {
                Text(found.title.isEmpty ? found.url.host ?? "" : found.title).font(.system(size: 15, weight: .semibold))
                Text(found.facts).font(.callout).foregroundStyle(Theme.muted).lineLimit(2)
            }.accessibilityElement(children: .combine).accessibilityIdentifier("feed.found")
        }
        InvestmentLabelled("名称") { TextField("名称", text: $name, prompt: Text("")).textFieldStyle(.roundedBorder).labelsHidden() }
        HStack(alignment: .top, spacing: 14) {
            InvestmentLabelled("分类") {
                Picker("分类", selection: $kind) { ForEach(["信息", "播客", "会议"], id: \.self) { Text($0) } }.secondaryPicker().labelsHidden().fixedSize()
            }
            InvestmentLabelled("检查频率") {
                Picker("检查频率", selection: $minutes) {
                    Text("每天").tag(1440); Text("每6小时").tag(360); Text("每小时").tag(60); Text("仅手动").tag(0)
                }.secondaryPicker().labelsHidden().fixedSize()
            }
        }
        if kind == "播客", isVideo, minutes > 0 {
            Toggle("自动收录新节目的字幕", isOn: $captions)
            Text("只收录有字幕的新节目，不下载音轨，不调用模型。").font(.caption).foregroundStyle(Theme.muted)
        }
        MoreSettings(isOpen: $more) {
            VStack(alignment: .leading, spacing: 12) {
                InvestmentLabelled("来源") {
                    Picker("来源", selection: $format) {
                        Text("RSS / Atom").tag("rss")
                        Text("YouTube 频道或播放列表").tag("youtube")
                        Text("网站栏目").tag("article")
                        Text("Substack").tag("substack")
                    }.secondaryPicker().labelsHidden().fixedSize()
                }
                InvestmentLabelled("分组") { TextField("分组", text: $group, prompt: Text("选填")).textFieldStyle(.roundedBorder).labelsHidden() }
                if kind != "信息", format == "rss" {
                    InvestmentLabelled("音频托管域名") {
                        TextField("音频托管域名", text: $host, prompt: Text("选填，多个用逗号隔开")).textFieldStyle(.roundedBorder).labelsHidden()
                    }
                }
            }.padding(.top, 10)
        }
    }

    private func check() {
        guard checking == nil, let url else { return }
        guard !SourceReach.isUnreadable(url) else { message = SourceReach.refusal; return }
        (found, unchecked, message) = (nil, false, "")
        checking = Task {
            defer { checking = nil }
            do {
                let result = try await FeedCheck.read(url)
                try Task.checkCancellation()
                found = result
                name = result.title.isEmpty ? result.url.host ?? "" : result.title
                format = result.format
                kind = result.format == "youtube" || result.hasAudio ? "播客" : "信息"
            } catch {
                guard !Task.isCancelled else { return }
                message = (error as? LibraryWriter.Failure)?.errorDescription ?? "没有读到这个地址，请核对后重试。"
            }
        }
    }

    private func add() {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, let url = format == found?.format ? found?.url : url, jobs.canEditSources else { return }
        guard !jobs.subscriptions.contains(where: { $0.url == url }) else { message = "已订阅此地址。"; return }
        guard !SourceReach.isUnreadable(url) else { message = SourceReach.refusal; return }
        guard let domain = kind == "信息" || format != "rss" ? "" : SubscriptionDesk.mediaHost(host) else { message = "请检查托管域名。"; return }
        var feed = Subscription(title: title, kind: kind, url: url, mediaHost: domain, format: format,
                                legacyGroup: SubscriptionDesk.normalizedGroup(group).isEmpty ? nil : SubscriptionDesk.normalizedGroup(group))
        feed.automatic = minutes > 0
        feed.interval = minutes
        if captions, feed.automatic, feed.supportsCaptions { feed.captionsSince = Date() }
        jobs.subscriptions.insert(feed, at: 0)
        done()
    }
}

/// The form as a window of its own, over the list of subscriptions.
struct FeedSheet: View {
    let jobs: LibraryJobs
    let added: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("添加订阅").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            FeedForm(jobs: jobs) { added(); dismiss() }
        }.padding(24).frame(width: 560, height: 480).background(Theme.paper)
    }
}
