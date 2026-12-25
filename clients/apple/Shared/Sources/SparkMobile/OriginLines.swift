import Foundation

/// The list of where a saved article came from and when, which may stand at its start. Those lines join the one line
/// below its title. They are only hidden, because marks and saved places count the characters. The rules are the Mac's.
public struct OriginLines: Sendable, Equatable {
    public var source, published, collected: String?
    /// The blocks that stand in the line below the title now.
    public var hidden = Set<Int>()

    /// Nil without such a list, or with neither day in it. `kept` are blocks that must stay, such as marked ones.
    public init?(_ blocks: [ArticleBlock], kept: Set<Int> = [], year: Int = Calendar.current.component(.year, from: Date())) {
        guard let start = blocks.prefix(4).firstIndex(where: { if case .item = $0.kind { true } else { false } }) else { return nil }
        for block in blocks[start...] {
            guard case .item(let text, _, let depth) = block.kind, depth == 0 else { break }
            // A link stays in the list, where it can be pressed.
            guard !kept.contains(block.id), !text.contains("]("), !text.contains("://"), !text.contains("!["),
                  let found = ArticleText.plain(text).wholeMatch(of: /(来源|发布时间|发表时间|收录时间)\s*[：:]\s*(\S.*?)\s*/) else { continue }
            let value = String(found.2)
            if found.1 == "来源" {
                source = value
            } else {
                guard let day = value.prefixMatch(of: /(\d{4})(?:年|-|\/)(\d{1,2})(?:月|-|\/)(\d{1,2})/), let y = Int(day.1), let month = Int(day.2), let date = Int(day.3) else { continue }
                let words = (y == year ? "" : "\(y) 年 ") + "\(month) 月 \(date) 日"
                if found.1 == "收录时间" { collected = words + "收录" } else { published = words + "发布" }
            }
            hidden.insert(block.id)
        }
        guard published != nil || collected != nil else { return nil }
    }
}
