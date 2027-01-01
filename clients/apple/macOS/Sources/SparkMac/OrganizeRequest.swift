import Foundation

/// What a model made of one word of the person. It only fills in the sheet: this Mac finds the articles, shows them,
/// and does nothing before the person confirms.
struct OrganizeRequest: Equatable {
    static let actions = ["加标签", "稍后再读", "星标", "折叠", "展开", "改标签名"]
    static let cannot = "这个我做不了。可以批量加标签、星标、稍后再读、折叠或展开，也可以把一个标签改名。"

    var action = ""
    /// The tag to add, or the new name.
    var tag = ""
    /// Words to look for, or the old name of a tag.
    var words = ""
    var source = ""

    /// Only names are sent with the question, no text of any article.
    static func question(_ word: String) -> String {
        """
        把下面这句整理资料的话变成一个 JSON 对象，只输出 JSON。字段：
        action：\(actions.joined(separator: "、"))之一；别的事填 ""。
        tag：要加的标签；改标签名时填新名字。
        words：用来找文章的关键词，没有就填 ""；改标签名时填旧名字。
        source：只整理某个来源时填来源名，从参考资料的来源里选，否则填 ""。
        不能删除、分享或改写文章。这句话：\(word)
        """
    }

    static func context(tags: [String], sources: [String]) -> String {
        "已有标签：" + tags.prefix(200).joined(separator: "、") + "\n来源：" + sources.prefix(200).joined(separator: "、")
    }

    /// Nil for what is none of the things this can do.
    static func read(_ answer: String) -> OrganizeRequest? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(ModelConnection.unwrapJSON(answer).utf8)) as? [String: Any] else { return nil }
        func text(_ key: String) -> String { String((object[key] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(80)) }
        let request = OrganizeRequest(action: text("action"), tag: text("tag"), words: text("words"), source: text("source"))
        guard actions.contains(request.action) else { return nil }
        if request.action == "加标签", request.tag.isEmpty { return nil }
        if request.action == "改标签名", request.tag.isEmpty || request.words.isEmpty || request.tag == request.words { return nil }
        return request
    }

    /// The one source that a name means: the one called so, or the only one with it in its name. Nil for several.
    static func resolve(_ source: String, among sources: [String]) -> String? {
        if source.isEmpty { return "" }
        if let same = sources.first(where: { $0.localizedCaseInsensitiveCompare(source) == .orderedSame }) { return same }
        let near = sources.filter { $0.localizedCaseInsensitiveContains(source) }
        return near.count == 1 ? near[0] : nil
    }

    /// Never the whole library: without words or a source, only what the person had chosen before.
    static func matches(_ article: Article, words: String, source: String, selection: Set<String>) -> Bool {
        if words.isEmpty, source.isEmpty { return selection.contains(article.id) }
        return (source.isEmpty || article.source == source) && (words.isEmpty || article.shelfMatch(words))
    }

}
