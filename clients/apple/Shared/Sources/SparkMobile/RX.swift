import Foundation

/// 正则的几个小工具（NSRegularExpression 写起来太啰嗦）
enum RX {
    nonisolated(unsafe) private static var cache: [String: NSRegularExpression] = [:]
    private static let lock = NSLock()

    static func re(_ p: String) -> NSRegularExpression {
        lock.withLock {
            if let r = cache[p] { return r }
            let r = try! NSRegularExpression(pattern: p)
            cache[p] = r
            return r
        }
    }

    /// 第一处匹配的各组（0 是整段），没匹配到的组是空串
    static func groups(_ p: String, _ s: String) -> [String]? {
        let ns = s as NSString
        guard let m = re(p).firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
    }

    /// 第一处匹配的第 1 组（没有组就是整段）
    static func first(_ p: String, _ s: String) -> String? {
        guard let g = groups(p, s) else { return nil }
        return g.count > 1 ? g[1] : g[0]
    }

    static func all(_ p: String, _ s: String) -> [[String]] {
        let ns = s as NSString
        return re(p).matches(in: s, range: NSRange(location: 0, length: ns.length)).map { m in
            (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
        }
    }

    static func sub(_ p: String, _ template: String, _ s: String) -> String {
        re(p).stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: template)
    }

    static func split(_ p: String, _ s: String) -> [String] {
        let ns = s as NSString
        var out: [String] = [], last = 0
        for m in re(p).matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            out.append(ns.substring(with: NSRange(location: last, length: m.range.location - last)))
            last = m.range.location + m.range.length
        }
        out.append(ns.substring(from: last))
        return out
    }
}
