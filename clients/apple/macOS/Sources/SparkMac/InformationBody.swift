import Foundation
import SparkMobile

/// Recognizes paid RSS tails and preserved Markdown links that point to the source article.
enum InformationBody {
    private static let readMore = #"(?is)<p(?:\s+[^<>]*)?>\s*<a\b([^<>]*)>\s*(?:<(?:strong|b|span)(?:\s+[^<>]*)?>\s*)*read\s+more\s*(?:</(?:strong|b|span)>\s*)*</a>\s*</p>\s*\z"#
    private static let href = #"(?i)\shref\s*=\s*(?:"([^"]+)"|'([^']+)')"#
    private static let substackAsset = #"(?i)\s(?:src|href)\s*=\s*["']https?://(?:[a-z0-9-]+\.)*substackcdn\.com(?=[:/?"'])"#

    static func removingPaidTail(_ html: String, article: URL, feed: URL) -> String? {
        guard hosted(article) || hosted(feed) || html.range(of:substackAsset,options:.regularExpression) != nil,
              let tail = html.range(of:readMore,options:.regularExpression),
              let attributesEnd = html[tail].range(of:"</a>",options:.caseInsensitive),
              let anchor = html[tail.lowerBound..<attributesEnd.lowerBound].range(of:#"(?i)<a\b[^<>]*>"#,options:.regularExpression)
        else { return nil }
        let tag = String(html[anchor])
        let pattern = try! NSRegularExpression(pattern:href)
        let source = tag as NSString
        guard let match = pattern.firstMatch(in:tag,range:NSRange(location:0,length:source.length)) else { return nil }
        let address = source.substring(with:match.range(at:match.range(at:1).location == NSNotFound ? 2 : 1))
        guard isSameArticle(DataCleanup.Escapes.entities(address), as:article) else { return nil }
        return String(html[..<tail.lowerBound])
    }

    private static func hosted(_ url: URL) -> Bool {
        let host = url.host?.lowercased() ?? ""
        return host == "substack.com" || host.hasSuffix(".substack.com")
    }

    private static func isSameArticle(_ address: String, as article: URL) -> Bool {
        let target = address.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !target.isEmpty, !target.hasPrefix("#"),
              let link = URL(string:target,relativeTo:article)?.absoluteURL,
              LocalTasks.valid(link), LocalTasks.valid(article),
              link.host?.lowercased() == article.host?.lowercased(),
              (link.port ?? 443) == (article.port ?? 443),
              let linkParts = URLComponents(url:link,resolvingAgainstBaseURL:true),
              let articleParts = URLComponents(url:article,resolvingAgainstBaseURL:true) else { return false }
        let slash = CharacterSet(charactersIn:"/")
        func identityQuery(_ url: URLComponents) -> [URLQueryItem] {
            (url.queryItems ?? []).filter { !$0.name.lowercased().hasPrefix("utm_") }
        }
        return linkParts.percentEncodedPath.trimmingCharacters(in:slash) ==
               articleParts.percentEncodedPath.trimmingCharacters(in:slash) &&
               identityQuery(linkParts) == identityQuery(articleParts)
    }

    static func hasPaidMarkdownTail(_ body: String, in markdown: String, images: [String]) -> Bool {
        let source = markdown.firstMatch(of: #/(?m)^\h*(?:- 原文链接[：:]\h*<?(https:\/\/[^\s>]+)>?|\[(?:原文|阅读原文|查看原文)\]\(<?(https:\/\/[^\s>)]+)>?\))\h*$/#)
        guard let address = source?.1 ?? source?.2, let article = URL(string:String(address)),
              hosted(article) || images.contains(where: {
                  guard let host = URL(string:$0)?.host?.lowercased() else { return false }
                  return host == "substackcdn.com" || host.hasSuffix(".substackcdn.com")
              }) else { return false }
        return hasSelfLinkedTail(body, article:article)
    }

    static func withoutReferenceDefinitions(_ body: String) -> String {
        body.replacingOccurrences(of:#"(?m)^[ \t]*(?:>[ \t]*)*\[[^\]\n]+\]:[ \t]*(?:\n[ \t]*)?[^\n]*"#,with:"",options:.regularExpression)
    }

    private static func hasSelfLinkedTail(_ body: String, article: URL) -> Bool {
        guard
              let tail = withoutReferenceDefinitions(body).firstMatch(of: #/(?i)(?:\A|\n[ \t]*\n)[ \t]*\*{0,2}\[\*{0,2}(?:read[ \t]+more|continue[ \t]+reading|read[ \t]+the[ \t]+full[ \t]+(?:article|story|post))\*{0,2}\]\((?:<([^>\s]+)>|([^\s)]+))\)\*{0,2}\s*\z/#),
              let target = tail.1 ?? tail.2 else { return false }
        return isSameArticle(String(target), as:article)
    }

    static func isExcerpt(_ text: String, article: URL) -> Bool {
        let body = ArticleTranslation.original(text.replacingOccurrences(of:"\r\n",with:"\n"))
        if hasSelfLinkedTail(body,article:article) { return true }
        let label = withoutReferenceDefinitions(body).trimmingCharacters(in:.whitespacesAndNewlines)
            .components(separatedBy:"\n\n").last ?? ""
        return label.range(of:#"(?i)^\s*(?:read more|continue reading|read the full (?:article|story|post))(?:\s+(?:on|at)\s+.{1,80})?[\s.!…→»›]*$"#,
                           options:.regularExpression) != nil
    }
}
