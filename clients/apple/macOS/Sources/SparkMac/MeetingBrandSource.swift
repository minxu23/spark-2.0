import Foundation

/// An agenda entered by the user or an explicitly identified conference website in a summary.
/// A site is never inferred from a speaker, a playlist or an ordinary reference.
struct MeetingBrandSource: Equatable, Sendable {
    let site: URL
    private let inline: UInt32?
    private let assets: [URL]
    private let needsPage: Bool

    static func website(_ value: String) -> URL? {
        guard value.utf8.count <= 1500, var parts = URLComponents(string: value),
              parts.scheme?.lowercased() == "https", parts.port == nil || parts.port == 443,
              parts.user == nil, parts.password == nil, parts.query == nil else { return nil }
        parts.fragment = nil
        guard let url = parts.url, MissingPicture.allowed(url.absoluteString) != nil,
              !Subscription.looksPrivate(url), !YouTubeGate.handles(url), let host = url.host?.lowercased(),
              !["youtube.com","youtu.be","vimeo.com","bilibili.com","linkedin.com","x.com","twitter.com",
                "facebook.com","zoom.us","eventbrite.com","luma.com","lu.ma","fnvirtual.app","sched.com"]
                .contains(where: { host == $0 || host.hasSuffix("." + $0) }) else { return nil }
        return url
    }

    static func summary(_ item: Article) -> Self? {
        guard item.kind == "会议", MeetingSummary.isSummary(item) ||
                item.title.contains(/(?i)大会总结|会议总结|会议综述|大会综述|conference (summary|overview)/) else { return nil }
        let docs = item.documents.map { item.originals[$0.path] ?? $0.markdown }
        var found = Set<URL>()
        var sources = [item.meta.feedSource, item.meta.episodeURL?.absoluteString ?? ""]
        for text in docs + [item.summary] + Array(item.sections.prefix(4)) where text.contains("https://") {
            var fenced = false
            for line in text.prefix(65536).split(whereSeparator: \.isNewline) {
                let row = line.trimmingCharacters(in: .whitespaces)
                if row.hasPrefix("~~~") || row.hasPrefix("```") { fenced.toggle(); continue }
                guard !fenced, row.utf8.count < 1800, row.contains("https://") else { continue }
                let plain = row.replacing("**", with: "").replacing(/^[#•*|>-]+\s*/, with: "")
                if let bare = plain.wholeMatch(of: /<?(https:\/\/[^\s<>]+)>?/) {
                    sources.append(String(bare.1))
                    continue
                }
                guard let m = plain.firstMatch(of: /(?i)^(.{1,42}?)\s*(?:\]\(\s*|[：:|]\s*(?:\[[^\]\n]*\]\(\s*)?)["'<]?(https:\/\/[^\s"'<>）)\]|，。]+)/) else { continue }
                let label = m.1.lowercased().filter { $0.isLetter }
                if ["网址","来源","链接","url","sourceurl","source"].contains(label) {
                    sources.append(String(m.2))
                    continue
                }
                guard label.wholeMatch(of: /(?:大会|会议|峰会|活动)?(?:官网|官方网站|主页|官方议程|官方网站链接|官网链接)|(?:会议|大会)(?:议程|网址|网站|链接)|(?:official|conference|meeting)(?:url|website|site|homepage|agenda)|agendaurl|website|homepage/) != nil,
                      let url = website(String(m.2)) else { continue }
                found.insert(url)
            }
        }
        // An unlabelled source can be a news story. Require a conference domain.
        if found.isEmpty {
            let tokens = [item.seriesName, MeetingCoverName.abbreviation(item.seriesName) ?? ""]
                .map { $0.lowercased().filter { $0.isLetter || $0.isNumber } }.filter { $0.count >= 4 }
            for value in sources {
                guard let url = website(value), let host = url.host?.lowercased() else { continue }
                let domain = host.hasPrefix("www.") ? host.dropFirst(4) : host[...]
                guard let name = domain.split(separator: ".").first, domain.split(separator: ".").count == 2,
                      tokens.contains(String(name).replacing("-", with: "")) else { continue }
                found.insert(url)
            }
        }
        guard found.count == 1, let link = found.first else { return nil }
        return Self(url: link)
    }

    init?(url: URL, page: String? = nil) {
        guard let site = Self.website(url.absoluteString) else { return nil }
        self.site = site
        needsPage = page == nil
        guard let page else { inline = nil; assets = []; return }
        let html = String(page.prefix(512_000)).replacing(/(?is)<!--.*?-->|<script\b.*?<\/script\s*>/, with: "")
        var css: URL?, icon: URL?, theme: UInt32?
        for tag in html.matches(of: /(?i)<(meta|link)\b([^>]{0,2048})>/) {
            var attributes = [String: String]()
            for m in tag.2.matches(of: /([a-zA-Z-]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+))/) {
                attributes[m.1.lowercased()] = String(m.2 ?? m.3 ?? m.4 ?? "")
            }
            if attributes["name"]?.lowercased() == "theme-color", let content = attributes["content"],
               let color = Self.parse(content) { theme = color; break }
            guard let href = attributes["href"], let rel = attributes["rel"]?.lowercased(),
                  let linked = URL(string: href, relativeTo: site)?.absoluteURL,
                  linked.host?.lowercased() == site.host?.lowercased(),
                  let asset = Self.website(linked.absoluteString) else { continue }
            if rel == "stylesheet", css == nil { css = asset }
            if ["icon","shortcut icon","apple-touch-icon"].contains(rel), icon == nil { icon = asset }
        }
        let styles = html.matches(of: /(?is)<style\b[^>]*>(.*?)<\/style\s*>/).map { String($0.1) }
        inline = theme ?? Self.cssColor(styles.joined(separator: "\n"))
        assets = [css, icon].compactMap { $0 }
    }

    private static func parse(_ raw: String) -> UInt32? {
        let hex = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard hex.first == "#" else { return nil }
        let code = hex.dropFirst()
        guard code.count == 3 || code.count == 6 else { return nil }
        let expanded = code.count == 3 ? code.map { "\($0)\($0)" }.joined() : String(code)
        guard let rgb = UInt32(expanded, radix: 16), adjusted(rgb) != nil else { return nil }
        return rgb
    }

    private static func cssColor(_ css: String) -> UInt32? {
        let css = css.replacing(/(?s)\/\*.*?\*\//, with: "")
        for m in css.matches(of: /(?i)--(?:brand|brand-color|brand-primary|primary|primary-color|color-primary|color-brand|accent-color)\s*:\s*(#[\da-f]{3,6})\b/) {
            if let rgb = parse(String(m.1)) { return rgb }
        }
        return nil
    }

    func resolve(load: MissingPicture.Load = MissingPicture.loadBrandAsset) async -> UInt32? {
        if let inline { return Self.adjusted(inline) }
        if needsPage {
            guard !Task.isCancelled, let data = try? await load(site),
                  let parsed = Self(url: site, page: String(decoding: data.prefix(768_000), as: UTF8.self)) else { return nil }
            return await parsed.resolve(load: load)
        }
        for url in assets where url != site {
            guard !Task.isCancelled, let data = try? await load(url), data.count <= MissingPicture.limit else { continue }
            if let raw = PodcastCoverColor.dominantRGB(data), let color = Self.adjusted(raw) { return color }
            let text = String(decoding: data.prefix(768_000), as: UTF8.self)
            if let raw = Self.cssColor(text) { return Self.adjusted(raw) }
            if text.prefix(1024).contains("<svg") {
                for fill in text.matches(of: /(?i)\bfill\s*=\s*["'](#[a-f0-9]{3,6})["']/) {
                    if let rgb = Self.parse(String(fill.1)) { return Self.adjusted(rgb) }
                }
            }
        }
        return nil
    }

    /// Same hue, saturation curve and luminance target as coverTone in the approved prototype.
    static func adjusted(_ rgb: UInt32) -> UInt32? {
        let values = [16, 8, 0].map { Double((rgb >> $0) & 255) / 255 }
        guard let hi = values.max(), let lo = values.min() else { return nil }
        let range = hi - lo
        guard range >= 0.08 else { return nil }
        let saturation = min(0.82, 0.27 + 0.59 * range / (1 - abs(hi + lo - 1)))
        func channels(_ lightness: Double) -> [Double] {
            let d = saturation * min(lightness, 1 - lightness)
            return values.map { lightness + (2 * ($0 - lo) / range - 1) * d }
        }
        var low = 0.0, high = 1.0
        for _ in 0..<24 {
            let mid = (low + high) / 2
            let linear = channels(mid).map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
            let y = 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
            if y < 0.176 { low = mid } else { high = mid }
        }
        return channels(low).reduce(0) { ($0 << 8) | UInt32(($1 * 255).rounded()) }
    }
}
