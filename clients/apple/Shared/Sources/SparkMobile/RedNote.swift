import Foundation

/// A note on Xiaohongshu. The page shows only its frame, and the note lies in a script beside it. After Spark 1.0 (`XHS.swift`).
/// Without an account and without cookies. A page that asks for one is reported as closed.
enum RedNote {
    static let hosts = ["xhslink.com", "xiaohongshu.com", "rednote.com"]
    static let mobileUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
    static let closed = "这条小红书笔记打不开：可能已删除、链接过期，或者需要登录、验证。"

    /// What the reader of pages takes out of one: the script, and then what the page says about itself.
    static let script = #"""
        const meta = name => [...document.querySelectorAll(`meta[property="${name}"],meta[name="${name}"]`)].map(e => e.content || '')
        const state = [...document.scripts].find(s => s.textContent.includes('window.__INITIAL_STATE__'))?.textContent || ''
        return [state.slice(0,4000000), meta('og:title')[0] || '', meta('og:description')[0] || meta('description')[0] || '', meta('og:type')[0] || '', ...meta('og:image').slice(0,30)]
        """#

    static func page(_ found: [String], at address: URL) throws -> Clipper.Page {
        let path = address.path().lowercased()
        guard !path.hasPrefix("/404"), !path.contains("login"), !path.contains("captcha"), found.count >= 4 else { throw SitePages.Failure(closed) }
        if let note = state(in: found[0]).flatMap({ note($0, name: path.firstMatch(of: /\/([0-9a-f]{24})(?:\/|$)/).map { String($0.1) }) }) {
            let user = note["user"] as? [String: Any]
            var pictures = (note["imageList"] as? [[String: Any]] ?? []).compactMap(best)
            let isFilm = note["type"] as? String == "video"
            if pictures.isEmpty, isFilm, let cover = (note["cover"] as? [String: Any]).flatMap(best) { pictures = [cover] }
            return try page(title: note["title"] as? String ?? "", text: note["desc"] as? String ?? "", pictures: pictures, isFilm: isFilm,
                            facts: ArticleFacts(author: ArticleFacts.name(user?["nickName"] as? String ?? user?["nickname"] as? String ?? ""),
                                                published: SitePages.moment(note["time"]) ?? SitePages.moment(note["lastUpdateTime"])))
        }
        // The front page and the page of a person have a title as well.
        guard path.contains(/\/(?:explore|discovery\/item|item|notes?)\/[0-9a-f]{24}(?:\/|$)/), !found[1].isEmpty,
              !found[1].contains(/你的生活指南|生活兴趣社区|登录|验证|(?i:global lifestyle)/) else { throw SitePages.Failure(closed) }
        return try page(title: found[1].replacing(/\s*[-|]\s*(?i:rednote|小红书)\s*$/, with: ""), text: found[2], pictures: Array(found[4...]), isFilm: found[3].lowercased().hasPrefix("video"), facts: .init())
    }

    private static func page(title: String, text: String, pictures: [String], isFilm: Bool, facts: ArticleFacts) throws -> Clipper.Page {
        let text = SitePages.words(words(text)), title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var known = Set<String>()
        let parts = (text.isEmpty ? [] : [text]) + (isFilm ? ["（视频笔记，视频没有存）"] : []) + pictures.filter { known.insert($0).inserted }.compactMap { SitePages.picture($0) }
        guard !parts.isEmpty else { throw SitePages.Failure(closed) }
        let short = title.isEmpty ? SitePages.title(from: text.replacing(/#\S+/, with: "")) : title
        return .init(title: short.isEmpty ? "小红书笔记" : short, text: parts.joined(separator: "\n\n"), facts: facts)
    }

    /// 「#话题[话题]#」 becomes 「#话题」, and every line a paragraph.
    static func words(_ text: String) -> String {
        text.replacing(/#([^#\[\]\n]+?)\[话题\]#/) { "#\($0.1) " }.replacing(/#?\[话题\]#?/, with: "").replacing(/[ \t]{2,}/, with: " ")
            .split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    private static func note(_ state: [String: Any], name: String?) -> [String: Any]? {
        // The page for phones, and then the one for computers.
        if let note = ((state["noteData"] as? [String: Any])?["data"] as? [String: Any])?["noteData"] as? [String: Any], !note.isEmpty { return note }
        let all = (state["note"] as? [String: Any])?["noteDetailMap"] as? [String: Any] ?? [:]
        // Others may lie beside the one that was asked for.
        let one = name.flatMap { all[$0] } ?? (name == nil && all.count == 1 ? all.values.first : nil)
        guard let note = (one as? [String: Any])?["note"] as? [String: Any] else { return nil }
        return note.isEmpty ? nil : note
    }

    private static func best(_ picture: [String: Any]) -> String? {
        let sizes = picture["infoList"] as? [[String: Any]] ?? []
        let usual = sizes.first { ($0["imageScene"] as? String)?.contains(/DFT|(?i:default)/) == true }
        return [picture["url"], usual?["url"], picture["urlDefault"], sizes.first?["url"]].lazy.compactMap { $0 as? String }.first { !$0.isEmpty }
    }

    private static func state(in script: String) -> [String: Any]? {
        guard let start = script.range(of: "window.__INITIAL_STATE__"), let brace = script[start.upperBound...].firstIndex(of: "{"),
              let end = script.lastIndex(of: "}"), brace < end else { return nil }
        return try? ForeignJSON.object(json(script[brace...end])) as? [String: Any]
    }

    /// The script says `undefined` where JSON says `null`. Inside of quotation marks it stays a word.
    static func json(_ script: some StringProtocol) -> Data {
        let bytes = Array(script.utf8), word = Array("undefined".utf8)
        var out = [UInt8](), place = 0, isText = false
        out.reserveCapacity(bytes.count)
        func isName(_ byte: UInt8) -> Bool { (0x30...0x39).contains(byte) || (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte) || byte == 0x5F || byte == 0x24 }
        while place < bytes.count {
            let byte = bytes[place]
            if isText, byte == 0x5C, place + 1 < bytes.count {
                out += bytes[place...(place + 1)]
                place += 2
                continue
            }
            if byte == 0x22 { isText.toggle() }
            let end = place + word.count
            if !isText, byte == word[0], end <= bytes.count, bytes[place..<end].elementsEqual(word), place == 0 || !isName(bytes[place - 1]), end == bytes.count || !isName(bytes[end]) {
                out += Array("null".utf8)
                place = end
                continue
            }
            out.append(byte)
            place += 1
        }
        return Data(out)
    }
}
