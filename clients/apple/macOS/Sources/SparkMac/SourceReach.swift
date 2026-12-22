import Foundation

/// Sources whose articles cannot be collected, or often cannot. The lists follow
/// packages/foundation/subscription_sources.py.
enum SourceReach {
    /// A dead feed, two sites that show their text only after running scripts, and one that answers feeds with
    /// a verification page.
    private static let unreadable = ["skyfall.dev", "chadnauseam.com", "danielwirtz.com", "venturebeat.com"]
    /// These feeds open, but the sites often refuse to serve the articles.
    private static let limited = ["fastcompany.com", "towardsai.net"]

    static let refusal = "这个来源的内容抓不到，暂不支持订阅。"
    static let importNote = "内容抓不到的来源（\(unreadable.joined(separator: "、"))）不会导入。"

    static func isUnreadable(_ url: URL) -> Bool { belongs(url, unreadable) }

    static func note(_ url: URL?) -> String? {
        guard let url else { return nil }
        if isUnreadable(url) { return "内容抓不到，建议退订" }
        return belongs(url, limited) ? "文章常被网站拦截，可能只收到一部分" : nil
    }

    private static func belongs(_ url: URL, _ sites: [String]) -> Bool {
        guard var host = url.host?.lowercased() else { return false }
        if host.hasSuffix(".") { host.removeLast() }
        return sites.contains { host == $0 || host.hasSuffix("." + $0) }
    }
}
