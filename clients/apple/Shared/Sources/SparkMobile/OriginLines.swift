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
                let words = (y == year ? "" : "\(y)年") + "\(month)月\(date)日"
                if found.1 == "收录时间" { collected = words + "收录" } else { published = words + "发布" }
            }
            hidden.insert(block.id)
        }
        guard published != nil || collected != nil else { return nil }
    }
}

/// A presentation of the leading facts only. Retain original blocks for selection and notes.
public struct TalkDetails {
    public let ids: Set<Int>
    public let caption: String
    public let video: URL?

    public init?(_ blocks: [ArticleBlock]) {
        var ids = Set<Int>(), speaker = "", length = "", video: URL?
        for block in blocks.prefix(10) {
            if ids.isEmpty, case .heading(_, let name) = block.kind, name == "整理" {
                ids.insert(block.id)
                continue
            }
            guard case .item(let text, _, 0) = block.kind,
                  let field = ArticleText.plain(text).wholeMatch(of: /(视频链接|链接|时长|播出时间|发言人|演讲者|说明)[：:]\s*(.+)/) else { break }
            let value = String(field.2)
            switch field.1 {
            case "时长": length = value
            case "发言人", "演讲者": speaker = value
            case "视频链接", "链接":
                let target = text.firstMatch(of: /https?:\/\/[^\s)>]+/).map { String($0.0) } ?? value
                video = ArticleBlock.webAddress(target)
            default: break
            }
            ids.insert(block.id)
        }
        guard ids.count >= 2, ids.count < blocks.count, video != nil || !length.isEmpty else { return nil }
        self.ids = ids
        self.video = video
        caption = [speaker, length].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

public enum ReportMap {
    public static func destination(_ label: String, in blocks: [ArticleBlock]) -> Int? {
        guard label.wholeMatch(of: /第\s*\d+\s*章/) != nil else { return nil }
        let matches = blocks.filter {
            guard case .heading(2, let title) = $0.kind else { return false }
            return title.replacing(" ", with: "").hasPrefix(label.replacing(" ", with: ""))
        }
        return matches.count == 1 ? matches.first?.id : nil
    }
}
