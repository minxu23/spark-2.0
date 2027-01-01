import Foundation
import ImageIO
import SparkCore
import UniformTypeIdentifiers

/// What another app hands over to the share sheet. The phone and the Mac read it the same way.
public struct ShareIntake: Sendable {
    public var title = ""
    public var address: String?
    public var text = ""
    public var visiblePage: VisiblePage?
    private(set) var sharedByApp = false
    /// What stood beside the address and is not the title.
    public var remark = ""
    public var files = [(name: String, data: Data)]()
    public var missed = 0
    /// Files left out because of the limits of the service.
    public var tooLarge = 0, tooMany = 0
    /// Files of a kind that the library cannot keep.
    public var refused = 0

    public init() {}

    public var isEmpty: Bool { address == nil && files.isEmpty && !SparkText.hasVisibleText(text) }

    /// A PDF alone is kept as a paper. The same rule as in the library.
    public var isPaper: Bool { address == nil && text.isEmpty && files.count == 1 && files[0].name.lowercased().hasSuffix(".pdf") }

    public static func isPicture(_ name: String) -> Bool {
        UTType(filenameExtension: URL(filePath: name).pathExtension)?.conforms(to: .image) == true
    }

    /// A small picture for the card. The whole one would not fit into the memory of an extension.
    public static func thumbnail(_ data: Data, size: Int = 240) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: size] as CFDictionary)
    }

    /// A file that `keeps` turns down is not read, so it takes no room from the others.
    @MainActor public static func read(_ items: [NSExtensionItem], readsVisiblePage: Bool = false,
                                       keeps: (String) -> Bool = { _ in true }) async -> ShareIntake {
        // An extension item is a provenance boundary. A neighbouring item's
        // text, title or attachment must not become the body of this link.
        if readsVisiblePage, items.count > 1 {
            var article: ShareIntake?
            var eligible = [NSExtensionItem]()
            for item in items {
                let part = await read([item], readsVisiblePage: true, keeps: keeps)
                if part.missed == 0 || !part.isEmpty { eligible.append(item) }
                if part.address != nil {
                    if article == nil || (article?.address == part.address && article?.visiblePage?.kind == .link &&
                                          part.visiblePage?.kind == .article) { article = part }
                }
            }
            if var article {
                article.missed += items.count - 1
                return article
            }
            // A multi-file share without a web address retains the file limits
            // and deduplication of the original attachment reader.
            // Never retry a rejected web share through the less restrictive file path.
            var files = await read(eligible, readsVisiblePage: false, keeps: keeps)
            files.missed += items.count - eligible.count
            return files
        }
        var result = ShareIntake(), size = 0
        var seen = Set<ObjectIdentifier>(), snippets = [String]()
        var rejectedPage = false, conflictingAddresses = false
        result.title = items.lazy.compactMap { $0.attributedTitle?.string ?? $0.attributedContentText?.string }.first { !$0.isEmpty } ?? ""
        for provider in items.flatMap({ $0.attachments ?? [] }) {
            guard !Task.isCancelled else { return result }
            guard seen.insert(ObjectIdentifier(provider)).inserted else { continue }
            let offersPage = readsVisiblePage && provider.registeredTypeIdentifiers.contains(UTType.propertyList.identifier)
            if offersPage, result.visiblePage?.kind != .selection {
                if let payload = await pagePayload(provider), let page = VisiblePage(json: payload) {
                    if result.visiblePage == nil || page.kind == .selection || (result.visiblePage?.kind == .link && page.kind != .link) {
                        result.visiblePage = page
                    }
                } else {
                    rejectedPage = true
                }
            }

            // A file also offers itself as an address, so files come first.
            // Safari's property list can also be advertised as generic data or text.
            if let type = provider.registeredContentTypes.first(where: { $0.conforms(to: .image) || $0.conforms(to: .pdf) || $0.conforms(to: .movie) })
                ?? (!offersPage && provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
                    ? provider.registeredContentTypes.first { $0.conforms(to: .data) && !$0.conforms(to: .url) } : nil) {
                // Some apps give no name, or one without an ending. The kind of the content then decides.
                guard keeps(named(provider.suggestedName ?? "file", ending: type.preferredFilenameExtension)) else { result.refused += 1; continue }
                guard result.files.count < InboxFolder.maxFiles else { result.tooMany += 1; continue }
                switch await file(provider, type, room: InboxFolder.maxBytes - size) {
                case .success(let file):
                    size += file.data.count
                    result.files.append(file)
                case .failure(.tooLarge): result.tooLarge += 1
                case .failure: result.missed += 1
                }
            } else if provider.canLoadObject(ofClass: URL.self), let url = await object(provider, URL.self),
                      ArticleBlock.webAddress(url.absoluteString) != nil {
                if let previous = result.address, LinkText.identity(previous) != LinkText.identity(url.absoluteString) {
                    conflictingAddresses = true
                }
                result.address = url.absoluteString
                // One provider can advertise two distinct representations. Never decode HTML or
                // turn the URL representation itself into an article.
                if readsVisiblePage, !offersPage, provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
                   let text = await plainWords(provider) {
                    snippets.append(text.trimmingCharacters(in: .whitespacesAndNewlines))
                }
            } else if !offersPage, let text = await words(provider) {
                snippets.append(text.trimmingCharacters(in: .whitespacesAndNewlines))
            } else if !offersPage {
                result.missed += 1
            }
        }
        // Safari may also offer the original URL, a login prompt and an unfiltered
        // page title as separate providers. None may replace the vetted snapshot.
        if let page = result.visiblePage {
            result.title = page.title
            if page.kind != .link, page.title.isEmpty || DefaultTitle.standsFor(page.address, page.title) {
                result.title = DefaultTitle.note(page.text)
            }
            result.address = page.address
            result.text = ""
            result.remark = ""
        } else if rejectedPage {
            result.title = ""
            result.address = (result.address ?? snippets.lazy.compactMap(Self.bareAddress).first).flatMap(VisiblePage.source)
            result.missed += 1
        } else if readsVisiblePage {
            let content = items.compactMap { $0.attributedContentText?.string.trimmingCharacters(in: .whitespacesAndNewlines) }
            let heading = items.compactMap { $0.attributedTitle?.string }.first { !$0.isEmpty } ?? ""
            let words = snippets + content + (heading.count > 120 || heading.contains("://") ? [heading] : [])
            if !result.mergePage(words, heading: heading, conflictingAddresses: conflictingAddresses) {
                // A plain text share may have both a real title and content but no URL.
                result.merge(result.address == nil && result.files.isEmpty ? snippets + content : snippets)
            }
        } else {
            result.merge(snippets)
        }
        result.settle()
        return result
    }

    @MainActor private static func pagePayload(_ provider: NSItemProvider) async -> String? {
        await withCheckedContinuation { done in
            provider.loadItem(forTypeIdentifier: UTType.propertyList.identifier) { value, _ in
                let envelope: [String: Any]?
                if let data = value as? Data, data.count <= 10 * 1024 * 1024 {
                    envelope = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
                } else {
                    envelope = value as? [String: Any]
                }
                let fields = envelope?[NSExtensionJavaScriptPreprocessingResultsKey] as? [String: Any]
                done.resume(returning: fields?["spark"] as? String)
            }
        }
    }

    /// A text representation can contain a title, a whole post, or just an invitation.
    /// Do not use the title as the body, or flatten paragraphs via LinkText.only.
    private mutating func mergePage(_ snippets: [String], heading: String, conflictingAddresses: Bool) -> Bool {
        let parts = snippets.map(Self.pageParts)
        let bare = snippets.lazy.compactMap(Self.bareAddress).first
        guard let raw = address ?? bare ?? parts.compactMap(\.address).first else { return false }
        guard let clean = VisiblePage.source(raw), let url = URL(string: clean) else {
            guard raw.lowercased().hasPrefix("https:") else { return false }
            title = ""
            address = nil
            missed += 1
            return true
        }
        guard !Clipper.isVideo(url), !Paper.isPDF(url), Paper.arxiv(url) == nil else { return false }
        let isPost = SitePages.isPost(url)
        let isWeChat = SitePages.articleURL(url) != nil
        let identity = LinkText.identity(clean)
        let safeTitle = heading.trimmingCharacters(in: .whitespacesAndNewlines)
        var name = safeTitle.count <= 120 && !safeTitle.contains("://") && !DefaultTitle.standsFor(raw, safeTitle)
            && VisiblePage.acceptsSharedText(safeTitle) ? safeTitle : ""
        var bodies = [String](), notes = [String]()
        var rejected = false
        for (original, part) in zip(snippets, parts) {
            var words = part.words
            if let link = part.address, VisiblePage.source(link).map(LinkText.identity) != identity {
                // Never pair a second post with this URL. Ordinary references within a
                // supplied article belong to its text, including the reference itself.
                guard let other = URL(string: link), !SitePages.isPost(other), SitePages.articleURL(other) == nil,
                      Self.isProse(words, post: isPost) else { continue }
                words = original
            }
            guard !words.isEmpty, words != name, !DefaultTitle.standsFor(raw, words) else { continue }
            guard VisiblePage.acceptsSharedText(words) else { missed += 1; rejected = true; continue }
            if Self.isInvitation(words) { rejected = true; continue }
            if Self.isProse(words, post: isPost) {
                // Some apps supply the same post as both contentText and a plain text item.
                if !bodies.contains(where: { $0.contains(words) }) {
                    bodies.removeAll { words.contains($0) }
                    bodies.append(words)
                }
            } else if !notes.contains(words) {
                notes.append(words)
            }
        }
        // Other sites may have a short selection, which the original intake keeps as a quote.
        guard isPost || isWeChat || rejected || conflictingAddresses || !bodies.isEmpty else { return false }
        address = clean
        if conflictingAddresses {
            bodies.removeAll()
            notes.removeAll()
            name = ""
            missed += 1
        }
        let body = bodies.joined(separator: "\n\n")
        if name.isEmpty, let first = notes.first, first.count <= 120, !body.contains(first) { name = notes.removeFirst() }
        if name.isEmpty, !body.isEmpty { name = DefaultTitle.note(body) }
        title = name
        remark = notes.filter { !body.contains($0) }.joined(separator: "\n\n")
        guard let page = VisiblePage(sharedText: body, address: clean, title: name) else {
            missed += 1
            return true
        }
        visiblePage = page
        sharedByApp = true
        return true
    }

    private static func pageParts(_ text: String) -> (address: String?, words: String) {
        if let link = sharedLink(in: text) {
            if let range = text.range(of: link.address) {
                var rest = text
                rest.removeSubrange(range)
                return (link.address, rest.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            return (link.address, link.rest)
        }
        // Long posts exceed the short-link detector's budget. Only an explicit source at
        // either boundary qualifies; a citation in the middle does not identify the post.
        let first = text.prefix { !$0.isWhitespace }
        if let link = bareAddress(String(first)) {
            return (link, text.dropFirst(first.count).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if let boundary = text.lastIndex(where: \.isWhitespace),
           let link = bareAddress(String(text[text.index(after: boundary)...])) {
            return (link, text[..<boundary].trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return (nil, text)
    }

    private static func isInvitation(_ text: String) -> Bool {
        guard text.count <= 240 else { return false }
        let invitation = #"复制.{0,12}(?:链接|打开)|点击.{0,10}(?:查看|阅读|打开)|(?:打开|下载|前往).{0,12}(?:微信|客户端|app|查看|阅读)|(?:分享|推荐)给你|快来看看|查看全文|展开全文|阅读全文"#
        let gate = #"登录后|完成验证|环境异常|访问受限|sign in to|log in to|access denied"#
        let english = #"check (?:this |it )?out|view (?:this |the )?(?:post|tweet)|open in (?:the )?app"#
        return text.range(of: "(?i)" + [invitation, gate, english].joined(separator: "|"), options: .regularExpression) != nil
    }

    private static func isProse(_ text: String, post: Bool) -> Bool {
        guard !text.hasSuffix("…"), !text.hasSuffix("...") else { return false }
        let letters = text.lazy.filter { $0.isLetter || $0.isNumber }.prefix(80).count
        let sentences = text.lazy.filter { "。！？!?.".contains($0) }.prefix(2).count
        return letters >= 80 || letters >= 36 && sentences > 0
            || letters >= 16 && (sentences >= 2 || text.contains(where: \.isNewline))
            || post && letters >= 8 && (sentences > 0 || letters >= 24)
    }

    /// Combine the providers after the page and its fallback URL are known.
    private mutating func merge(_ snippets: [String]) {
        let sourceTitle = title
        let fallback = address ?? snippets.lazy.compactMap(Self.bareAddress).first
        address = fallback
        let fallbackKey = fallback.map(LinkText.identity)
        if let link = Self.sharedLink(in: title), matches(link.address, fallbackKey: fallbackKey) {
            title = String(link.rest.prefix(120))
        }
        var seenText = Set<String>(), seenRemarks = Set<String>()
        for snippet in snippets {
            let compact = snippet.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !compact.isEmpty, seenText.insert(snippet).inserted else { continue }
            let titles = [title, sourceTitle].map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            if let link = Self.sharedLink(in: snippet) {
                if address == nil {
                    // Many apps share a title, the address and an invitation as one text.
                    address = link.address
                    if title.isEmpty || title == snippet { title = String(link.rest.prefix(120)) }
                    if !link.rest.isEmpty, link.rest != title, seenRemarks.insert(link.rest).inserted {
                        remark += (remark.isEmpty ? "" : "\n\n") + link.rest
                    }
                    continue
                }
                if matches(link.address, fallbackKey: fallbackKey) {
                    if link.rest.isEmpty || titles.contains(link.rest) { continue }
                    let note = Self.withoutTitle(link.rest, titles: titles)
                    if note != link.rest {
                        if !note.isEmpty, seenRemarks.insert(note).inserted {
                            remark += (remark.isEmpty ? "" : "\n\n") + note
                        }
                        continue
                    }
                }
            }
            if !titles.contains(compact) { text += (text.isEmpty ? "" : "\n\n") + snippet }
        }
    }

    private func matches(_ incoming: String, fallbackKey: String?) -> Bool {
        let incomingKey = LinkText.identity(incoming)
        let addressKey = address.map(LinkText.identity)
        return incomingKey == addressKey || incomingKey == fallbackKey
    }

    private static func sharedLink(in text: String) -> (address: String, rest: String)? {
        bareAddress(text).map { (address: $0, rest: "") } ?? LinkText.only(in: text)
    }

    private static func bareAddress(_ text: String) -> String? {
        guard !text.contains(where: \.isWhitespace) else { return nil }
        return ArticleBlock.webAddress(text)?.absoluteString
    }

    private static func withoutTitle(_ text: String, titles: [String]) -> String {
        for title in titles where !title.isEmpty {
            if text.hasPrefix(title + " ") { return String(text.dropFirst(title.count + 1)) }
            if text.hasSuffix(" " + title) { return String(text.dropLast(title.count + 1)) }
        }
        return text
    }

    /// The title, when the other app gave none or too much of one.
    mutating func settle() {
        let first = Optional(DefaultTitle.note(text)).flatMap { $0.isEmpty ? nil : $0 }
        if title.count > 120 {
            // Some apps put the whole text where the title belongs.
            if text.isEmpty, visiblePage == nil { text = title }
            title = String(title.split(separator: "\n").first?.prefix(60) ?? "")
        }
        let given = !title.isEmpty
        if title.isEmpty { title = first ?? files.first?.name ?? address.flatMap(DefaultTitle.link) ?? "未命名" }
        // A title that came alone is what was shared, but not when files were left out.
        if given, address == nil, files.isEmpty, text.isEmpty, missed + tooLarge + tooMany + refused == 0 { text = title }
    }

    /// The name of a file with an ending that says its kind. A dot in a name, as in a time of day, is no ending.
    static func named(_ name: String, ending: String?) -> String {
        guard let ending, !ending.isEmpty, UTType(filenameExtension: URL(filePath: name).pathExtension)?.isDeclared != true else { return name }
        return name + "." + ending
    }

    @MainActor private static func file(_ provider: NSItemProvider, _ type: UTType, room: Int) async -> Result<(name: String, data: Data), InboxFolder.Problem> {
        let suggested = provider.suggestedName
        return await withCheckedContinuation { done in
            _ = provider.loadFileRepresentation(for: type) { url, _, _ in
                // The file is gone when this closure ends. A large one would end the extension, so its size is asked first.
                guard let url, let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return done.resume(returning: .failure(.disk)) }
                guard size <= room else { return done.resume(returning: .failure(.tooLarge)) }
                guard let data = try? Data(contentsOf: url) else { return done.resume(returning: .failure(.disk)) }
                var name = suggested ?? url.lastPathComponent
                name = named(name, ending: url.pathExtension)
                done.resume(returning: .success((name, data)))
            }
        }
    }

    /// Safari names selected words only plain text, without an encoding, and then the system reads no string from them.
    @MainActor private static func words(_ provider: NSItemProvider) async -> String? {
        if provider.canLoadObject(ofClass: String.self), let text = await object(provider, String.self) { return text }
        guard provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) else { return nil }
        return await plainWords(provider)
    }

    @MainActor private static func plainWords(_ provider: NSItemProvider) async -> String? {
        let type = provider.registeredContentTypes.first { $0.conforms(to: .plainText) } ?? .plainText
        return await withCheckedContinuation { done in
            provider.loadItem(forTypeIdentifier: type.identifier) { value, _ in
                let text: String? = switch value {
                case let text as String: text
                case let text as NSAttributedString: text.string
                case let data as Data: String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16)
                default: nil
                }
                done.resume(returning: text)
            }
        }
    }

    @MainActor private static func object<T: _ObjectiveCBridgeable & Sendable>(_ provider: NSItemProvider, _ type: T.Type) async -> T?
        where T._ObjectiveCType: NSItemProviderReading {
        await withCheckedContinuation { done in
            _ = provider.loadObject(ofClass: type) { value, _ in done.resume(returning: value) }
        }
    }
}
