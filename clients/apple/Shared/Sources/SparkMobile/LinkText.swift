import Foundation

/// Addresses inside shared or pasted text, after Spark 1.0 (`ClipLink.swift`). Many apps share 「标题… 链接 提示语」.
public enum LinkText {
    /// No address holds these as they are.
    private static let stops = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "“”‘’「」『』（）【】《》〈〉，。！？；：、…"))

    /// The address and the words around it. Nil for a text of its own that only mentions a page, or that names more than one.
    public static func only(in text: String) -> (address: String, rest: String)? {
        // Looking for addresses in a whole book would take long, and it is no shared link.
        guard text.utf16.count <= 4000, let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        let whole = text as NSString
        var found: (address: String, range: NSRange)?
        for match in detector.matches(in: text, range: NSRange(location: 0, length: whole.length)) {
            let raw = whole.substring(with: match.range), words = trimmed(String(String.UnicodeScalarView(raw.unicodeScalars.prefix { !stops.contains($0) })))
            // Only what the person can see as an address: "example.com" in a sentence is a name.
            guard words.lowercased().hasPrefix("http"),
                  let url = words == raw ? match.url : detector.firstMatch(in: words, range: NSRange(location: 0, length: (words as NSString).length))?.url,
                  let address = ArticleBlock.webAddress(url.absoluteString)?.absoluteString else { continue }
            guard found == nil || found?.address == address else { return nil }
            if found == nil { found = (address, NSRange(location: match.range.location, length: (words as NSString).length)) }
        }
        guard let found else { return nil }
        let rest = whole.replacingCharacters(in: found.range, with: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return rest.count <= 200 ? (found.address, rest) : nil
    }

    private static func trimmed(_ text: String) -> String {
        var text = text
        while let last = text.last {
            func isOpen(_ open: Character, _ close: Character) -> Bool { last == close && text.filter { $0 == open }.count < text.filter { $0 == close }.count }
            guard ".,;:!?'*\"".contains(last) || isOpen("(", ")") || isOpen("[", "]") else { break }
            text.removeLast()
        }
        return text
    }

    /// The same for two addresses of one page: without the marks of advertising and the place in the page.
    static func identity(_ address: String) -> String {
        guard var parts = URLComponents(string: address.trimmingCharacters(in: .whitespacesAndNewlines)), let host = parts.host else { return address }
        if let video = InboxItem.video(in: address) { return "video:" + video }
        // A paper has a page, a text and a PDF, and a post has the names of two sites.
        if let url = parts.url, let paper = Paper.arxiv(url) { return "arxiv:" + paper }
        if let url = parts.url, let post = XPost.id(in: url) { return "x:" + post }
        (parts.scheme, parts.host) = ("https", host.lowercased())
        if parts.port == 80 || parts.port == 443 { parts.port = nil }
        let kept = (parts.percentEncodedQuery ?? "").split(separator: "&").filter { item in
            let name = item.split(separator: "=", maxSplits: 1).first?.lowercased() ?? ""
            return !name.hasPrefix("utm_") && !["fbclid", "gclid", "spm"].contains(name)
        }
        parts.percentEncodedQuery = kept.isEmpty ? nil : kept.joined(separator: "&")
        // Some sites tell their pages apart by it.
        if let place = parts.fragment, !place.hasPrefix("/"), !place.hasPrefix("!") { parts.fragment = nil }
        return parts.string ?? address
    }
}
