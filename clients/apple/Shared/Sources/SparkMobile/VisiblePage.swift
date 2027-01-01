import Foundation
import WebKit

/// A bounded article from the user's open tab or a plain-text share. Neither the DOM nor credentials cross into the inbox.
public struct VisiblePage: Sendable {
    public enum Kind: String, Codable, Sendable { case article, selection, partial, link }
    public let address, title, text: String
    public let kind: Kind
    public let imageCount: Int
    let facts: ArticleFacts
    let embedded: [String: Data]

    private struct Payload: Decodable {
        struct Image: Decodable { let url, data: String }
        let address, text: String
        let title, author, published: String?
        let kind: Kind
        let images: [Image]?
    }

    public init?(json: String) {
        guard json.utf8.count <= 9 * 1024 * 1024,
              let p = try? JSONDecoder().decode(Payload.self, from: Data(json.utf8)),
              let url = Self.source(p.address), p.text.utf8.count <= 512 * 1024,
              (p.images?.count ?? 0) <= PagePictures.most else { return nil }
        address = url
        let heading = String((p.title ?? "").prefix(500))
        title = Self.unsafe(heading) ? "" : heading
        kind = p.kind
        let author = String((p.author ?? "").prefix(160))
        facts = ArticleFacts(author: ArticleFacts.name(Self.unsafe(author) ? "" : author),
                             published: ArticleFacts.moment(String((p.published ?? "").prefix(128))))
        guard kind != .link else {
            text = ""
            imageCount = 0
            embedded = [:]
            return
        }
        let body = p.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty, !body.contains("\0"), !Self.unsafe(body) else { return nil }
        text = body
        let refs = PagePictures.references(in: body)
        guard refs.count <= 512 else { return nil }
        let urls = Set(refs.map(\.address))
        imageCount = urls.count
        var data = [String: Data](), capacity = 4 * 1024 * 1024
        for image in p.images ?? [] where urls.contains(image.url) && data[image.url] == nil {
            guard let bytes = Data(base64Encoded: image.data), !bytes.isEmpty,
                  bytes.count <= capacity else { continue }
            capacity -= bytes.count
            data[image.url] = bytes
        }
        embedded = data
    }

    /// Plain text supplied by the sharing app has no DOM, author metadata or embedded files.
    /// Keep it subject to the same limits and secret checks as a browser snapshot.
    init?(sharedText: String, address: String, title: String) {
        guard let clean = Self.source(address), Self.acceptsSharedText(sharedText),
              title.utf8.count <= 4096, Self.acceptsSharedText(title) else { return nil }
        self.address = clean
        self.title = title
        text = SitePages.words(sharedText)
        kind = text.isEmpty ? .link : .article
        facts = ArticleFacts()
        imageCount = 0
        embedded = [:]
    }

    static func acceptsSharedText(_ value: String) -> Bool {
        value.utf8.count <= 512 * 1024 && !value.contains("\0") && !unsafe(value)
            && value.range(of: #"(?i)https?://[^/\s?#]*@|\beyJ[\w-]+\.[\w-]+\.[\w-]+|\b(?:sk-[\w-]{12,}|gh[pousr]_[\w-]{12,}|AKIA[A-Z0-9]{16})"#, options: .regularExpression) == nil
    }

    private static func unsafe(_ string: String) -> Bool {
        if string.range(of: #"(?i)<(?:script|iframe|input|textarea|form|object|embed)\b|(?:password|passwd|cookie|authorization|(?:access|refresh|id)?[_-]?token|api[_-]?key|secret|session(?:id)?|密码|口令|密钥)\s*["']?\s*[:=：]\s*\S|\b(?:Bearer|Basic)\s+[\w.+/~=-]{8,}"#, options: .regularExpression) != nil { return true }
        return string.matches(of: /https?:\/\/[^\s<>]+/).contains { sensitive(String($0.output)) }
    }

    /// Keep document identity parameters, never a login ticket or a redirect to a signed URL.
    static func source(_ address: String) -> String? {
        guard address.utf8.count <= 4096, let raw = URL(string: address),
              raw.scheme?.lowercased() == "https", let url = FeedSource.encrypted(raw),
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let safe = (parts.percentEncodedQuery ?? "").split(separator: "&").filter { pair in
            guard let name = pair.split(separator: "=", maxSplits: 1).first?.removingPercentEncoding?.lowercased() else { return false }
            return !name.hasPrefix("utm_") && !pair.contains(";") && !sensitive(String(pair))
        }
        parts.percentEncodedQuery = safe.isEmpty ? nil : safe.joined(separator: "&")
        if let fragment = parts.fragment, !fragment.hasPrefix("/") || sensitive(fragment) { parts.fragment = nil }
        guard !sensitive(parts.path) else { return nil }
        return parts.string
    }

    private static func sensitive(_ raw: String) -> Bool {
        var value = raw.lowercased()
        for _ in 0..<4 {
            if value.range(of: #"(?:^|[?&/;#])(?:[^=/?&;#]*(?:token|secret|passw|credential|signature|session|cookie|ticket|nonce|bearer|csrf|xsrf|authoriz|access[-._]?key|api[-._]?key|x-amz-|x-goog-)[^=/?&;#]*|key|sig|sign|sid|auth|code|state|pwd|uin|openid|jwt|skey|pass_ticket|redirect(?:_uri)?|expires)(?:=|/)"#, options: .regularExpression) != nil { return true }
            guard let next = value.removingPercentEncoding, next != value else { return false }
            value = next.lowercased()
        }
        return true
    }

    static var scriptURL: URL? { Bundle.module.url(forResource: "VisiblePage", withExtension: "js") }

    /// The app executes the same local script as Safari, isolated from the page's JS globals.
    @MainActor static func extract(from view: WKWebView, expected: URL) async throws -> VisiblePage {
        guard !view.isLoading, let address = view.url,
              address.fragment(percentEncoded: true) == expected.fragment(percentEncoded: true),
              LinkText.identity(address.absoluteString) == LinkText.identity(expected.absoluteString),
              let clean = source(address.absoluteString), let wanted = source(expected.absoluteString),
              LinkText.identity(clean) == LinkText.identity(wanted),
              let file = scriptURL else {
            throw SitePages.Failure("请等原文章加载完成。已跳转到其他页面时，请先返回文章。")
        }
        let script = try String(contentsOf: file, encoding: .utf8)
        let result: String? = await withCheckedContinuation { continuation in
            view.callAsyncJavaScript(script + "\nreturn sparkVisiblePage();", arguments: [:], in: nil, in: .defaultClient) { answer in
                continuation.resume(returning: (try? answer.get()) as? String)
            }
        }
        guard view.url == address, !view.isLoading, let json = result,
              let page = VisiblePage(json: json), LinkText.identity(page.address) == LinkText.identity(clean) else {
            throw SitePages.Failure("网页已变化或尚未显示正文，请确认后再读。")
        }
        return page
    }
}
