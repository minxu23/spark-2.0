import Foundation

/// Which sources carry the same original. Only the evidence count changes:
/// nothing is removed or rewritten. A doubtful match is labelled, never merged.
struct OriginGroups {
    /// 1-based source numbers sharing one original link.
    let same: [[Int]]
    /// Sources that merely point at the same primary.
    let maybe: [[Int]]

    init(_ sources: [ResearchCorpus.Source]) {
        var own = [String:[Int]](), cited = [String:Set<Int>]()
        var keys = [Int:String]()
        for (i, source) in sources.enumerated() {
            let number = i + 1
            if let key = Self.ownKey(source) {
                own[key, default: []].append(number)
                keys[number] = key
            }
            var named = Set(source.paragraphs.flatMap(Self.primaries))
            if let key = keys[number] { named.remove(key) }
            // A survey naming many works is not a retelling of any of them.
            if named.count <= 2 { for key in named { cited[key, default: []].insert(number) } }
        }
        let same = own.values.filter { $0.count > 1 }.sorted { $0[0] < $1[0] }
        for (key, members) in own where cited[key] != nil { cited[key]?.formUnion(members) }
        var seen = Set<[Int]>(same)
        maybe = cited.values.map { $0.sorted() }.filter { $0.count > 1 }
            .sorted { $0.lexicographicallyPrecedes($1) }.filter { seen.insert($0).inserted }
        self.same = same
    }

    /// Lines for the passages shown in one request or printed in the report.
    func notes(_ ids: [Int], source: [Int:Int]) -> [String] {
        func lines(_ groups: [[Int]], _ label: String) -> [String] {
            groups.compactMap { group in
                let hit = Set(ids.filter { source[$0].map(group.contains) == true }).sorted()
                guard Set(hit.compactMap { source[$0] }).count > 1 else { return nil }
                return hit.map { "E\($0)" }.joined(separator: "、") + label
            }
        }
        return lines(same, "同一出处，只算一份证据") + lines(maybe, "可能同源，勿当作独立复现")
    }

    func guide(_ ids: [Int], source: [Int:Int]) -> String {
        let rows = notes(ids, source: source)
        return rows.isEmpty ? "" : "\n来源关系：" + rows.joined(separator: "；")
    }

    func report(_ used: Set<Int>) -> String {
        func lines(_ groups: [[Int]], _ label: String) -> [String] {
            groups.compactMap { group in
                let hit = group.filter(used.contains)
                return hit.count > 1 ? "- " + hit.map { "资料\($0)" }.joined(separator: "、") + label : nil
            }
        }
        let rows = lines(same, " 同一出处，按一份证据看待。") + lines(maybe, " 可能同源，不能当作独立复现。")
        return rows.isEmpty ? "" : "\n\n## 来源说明\n\n" + rows.joined(separator: "\n")
    }

    private static func ownKey(_ source: ResearchCorpus.Source) -> String? {
        for line in source.paragraphs.prefix(5).flatMap({ $0.split(separator: "\n") }) {
            guard ["- 视频链接：", "- 链接：", "- 原始链接："].contains(where: { line.hasPrefix($0) }),
                  let start = line.range(of: "http") else { continue }
            let link = String(line[start.lowerBound...].prefix { !$0.isWhitespace && $0 != ">" && $0 != ")" })
            if let key = primaries(link).first { return key }
            var parts = URLComponents(string: link)
            parts?.fragment = nil
            let query = parts?.queryItems?.filter { !$0.name.hasPrefix("utm_") && !["spm","from","si"].contains($0.name) }
            parts?.queryItems = query
            if parts?.queryItems?.isEmpty == true { parts?.queryItems = nil }
            guard let parts, let host = parts.host, parts.path.count > 1 || parts.query != nil else { return nil }
            return host.lowercased() + parts.path + (parts.query.map { "?" + $0 } ?? "")
        }
        return nil
    }

    /// Video, arXiv and DOI identifiers, the ones that name an original.
    private static func primaries(_ text: String) -> [String] {
        let video = #/(?:youtube\.com/watch\?(?:[^\s#]*&)?v=|youtu\.be/|youtube\.com/(?:embed|shorts)/)([A-Za-z0-9_\-]{11})/#
        let paper = #/arxiv\.org/(?:abs|pdf|html)/([0-9]{4}\.[0-9]{4,5})/#
        let doi = #/doi\.org/(10\.[0-9]{4,9}/[A-Za-z0-9._\-\/]*[A-Za-z0-9])/#
        return text.matches(of: video).map { "video/" + $0.1 }
            + text.matches(of: paper).map { "arxiv/" + $0.1 }
            + text.matches(of: doi).map { "doi/" + $0.1.lowercased() }
    }
}
