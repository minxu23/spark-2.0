import Foundation

/// A post on X. Its page shows nothing without an account, so its words come from the public interface of FxTwitter,
/// as in Spark 1.0 (`XPost.swift`). FxTwitter learns the number of the post, and nothing about the person but the network address.
enum XPost {
    static func id(in url: URL) -> String? {
        guard let host = url.host()?.lowercased(), ["x.com", "twitter.com"].contains(where: { host == $0 || ["www." + $0, "m." + $0, "mobile." + $0].contains(host) }) else { return nil }
        return url.path().firstMatch(of: /\/status(?:es)?\/([0-9]{1,25})(?:\/|$)/).map { String($0.1) }
    }

    private static let gone = "没有取到这条帖子：可能已经删除，或者只给关注的人看。"

    static func read(_ id: String, load: Subscriptions.Load) async throws -> Clipper.Page {
        var request = URLRequest(url: URL(string: "https://api.fxtwitter.com/i/status/\(id)")!)
        request.setValue("Spark/1.0", forHTTPHeaderField: "User-Agent")
        do { return try page(try await load(request).data, id: id) } catch let refused as FeedSource.Refused {
            throw SitePages.Failure([401, 404].contains(refused.status) ? gone : "FxTwitter 暂时没有给出这条帖子（\(refused.status)），过一会儿再试。")
        }
    }

    static func page(_ data: Data, id: String) throws -> Clipper.Page {
        let reply = try? ForeignJSON.object(data) as? [String: Any]
        if let code = reply?["code"] as? Int, [401, 404].contains(code) { throw SitePages.Failure(gone) }
        guard let post = reply?["tweet"] as? [String: Any] else { throw SitePages.Failure("FxTwitter 给出的内容读不出来。") }
        let author = ArticleFacts.name((post["author"] as? [String: Any])?["name"] as? String ?? "")
        let facts = ArticleFacts(author: author, published: SitePages.moment(post["created_timestamp"]))
        if let article = post["article"] as? [String: Any], let text = markdown(of: article), !text.isEmpty {
            let cover = SitePages.picture(((article["cover_media"] as? [String: Any])?["media_info"] as? [String: Any])?["original_img_url"])
            return .init(title: article["title"] as? String ?? "", text: [cover, text].compactMap { $0 }.joined(separator: "\n\n"), facts: facts)
        }
        let text = (post["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var parts = lines(text)
        if let quoted = post["quote"] as? [String: Any], let words = quoted["text"] as? String, !words.isEmpty {
            let name = ArticleFacts.name((quoted["author"] as? [String: Any])?["name"] as? String ?? "").map { [SitePages.words($0) + "："] } ?? []
            parts.append((name + lines(words)).map { "> " + $0 }.joined(separator: "\n>\n"))
        }
        let media = post["media"] as? [String: Any], all = media?["all"] as? [[String: Any]] ?? []
        parts += all.compactMap { SitePages.picture($0["type"] as? String == "photo" ? $0["url"] : $0["thumbnail_url"]) }
        // A film stays where it is.
        if let film = (media?["videos"] as? [[String: Any]])?.first {
            let seconds = (film["duration"] as? Double).map { Int(min(max($0, 0), 1_000_000).rounded()) } ?? 0, isMoving = film["type"] as? String == "gif"
            parts.append((isMoving ? "动图" : "视频" + (seconds > 0 ? "（\(ArticleFacts.duration(seconds))）" : "")) + "：[在 X 上看](<https://x.com/i/status/\(id)>)")
        }
        guard !parts.isEmpty else { throw SitePages.Failure("这条帖子没有内容。") }
        return .init(title: SitePages.title(from: text), text: parts.joined(separator: "\n\n"), facts: facts)
    }

    private static func lines(_ text: String) -> [String] {
        SitePages.words(text).split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// The paragraphs of a long article on X.
    private static func markdown(of article: [String: Any]) -> String? {
        guard let content = article["content"] as? [String: Any], let blocks = content["blocks"] as? [[String: Any]] else { return nil }
        var pictures = [String: Any](), places = [String: String]()
        for media in article["media_entities"] as? [[String: Any]] ?? [] {
            if let id = media["media_id"] as? String { pictures[id] = (media["media_info"] as? [String: Any])?["original_img_url"] }
        }
        for entity in content["entityMap"] as? [[String: Any]] ?? [] {
            guard let key = entity["key"].map({ "\($0)" }),
                  let id = (((entity["value"] as? [String: Any])?["data"] as? [String: Any])?["mediaItems"] as? [[String: Any]])?.first?["mediaId"] as? String else { continue }
            places[key] = id
        }
        var parts = [String](), number = 0
        for block in blocks {
            let text = SitePages.words(block["text"] as? String ?? "").split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces), type = block["type"] as? String ?? ""
            number = type == "ordered-list-item" ? number + 1 : 0
            if type == "atomic" {
                let key = ((block["entityRanges"] as? [[String: Any]])?.first?["key"]).map { "\($0)" }
                if let picture = key.flatMap({ places[$0] }).flatMap({ SitePages.picture(pictures[$0]) }) { parts.append(picture) }
                continue
            }
            guard !text.isEmpty else { continue }
            let mark = switch type {
            case "header-one", "header-two": "## "
            case "header-three": "### "
            case "blockquote": "> "
            case "unordered-list-item": "- "
            case "ordered-list-item": "\(number). "
            default: ""
            }
            parts.append(mark + text)
        }
        return parts.joined(separator: "\n\n")
    }
}
