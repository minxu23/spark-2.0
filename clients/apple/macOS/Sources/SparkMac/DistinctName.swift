import Foundation

/// The names a file may take when its own is used by another one. No number is ever put behind a name, and no file is
/// written over: where it comes from is said, else when, else a mark of what it is. See docs/产品规格/文档命名规则.md.
enum DistinctName {
    /// In the order in which they are tried; the first is the name itself. `stem` may begin with folders. A time without
    /// hours, such as a day of publication, says nothing here. Where all are taken, nothing is written.
    static func candidates(_ stem: String, end: String = ".md", source: String = "", time: Date? = nil, identity: String) -> [String] {
        let cut = stem.lastIndex(of: "/").map { stem.index(after: $0) } ?? stem.startIndex
        let folder = String(stem[..<cut]), name = String(stem[cut...])
        var marks = [""]
        let from = clean(source)
        if !from.isEmpty, !name.contains(from), !folder.split(separator: "/").contains(where: { $0 == from }) { marks.append(from) }
        if let time {
            let at = Calendar(identifier: .gregorian).dateComponents([.hour, .minute, .second], from: time)
            let (hour, minute, second) = (at.hour ?? 0, at.minute ?? 0, at.second ?? 0)
            if hour != 0 || minute != 0 || second != 0 {
                marks += [String(format: "%02d%02d", hour, minute), String(format: "%02d%02d%02d", hour, minute, second)]
            }
        }
        marks.append(String(LibraryWriter.hash(identity).prefix(8)))
        return marks.map { mark in
            let suffix = (mark.isEmpty ? "" : "（\(mark)）") + end
            return folder + Subscription.fitArchiveName(name, bytes: 255 - suffix.utf8.count) + suffix
        }
    }

    /// Whether `file` is one of the names of `stem`, those with `_2` from before among them.
    static func matches(_ file: String, stem: String, end: String = ".md") -> Bool {
        guard file.hasSuffix(end) else { return false }
        var base = String(file.dropLast(end.count)), suffix = ""
        if Subscription.fitArchiveName(stem, bytes: 255 - end.utf8.count) == base { return true }
        if let found = base.firstMatch(of: /（[^（）]*）$|_[0-9]{1,3}$/) {
            suffix = String(found.0)
            base = String(base[..<found.range.lowerBound])
        }
        return !suffix.isEmpty && Subscription.fitArchiveName(stem, bytes: 255 - (suffix + end).utf8.count) == base
    }

    static func taken() -> LibraryWriter.Failure { .init("同名文件太多，没有写入任何文件，请先整理。") }

    private static func clean(_ source: String) -> String {
        let refused = Set("\\/:*?\"<>|#^[]（）")
        let words = String(source.map { refused.contains($0) || $0.isNewline || $0 == "\t" || $0 == "\0" ? " " : $0 })
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return String(words.drop { $0 == "." }.prefix(30)).trimmingCharacters(in: .whitespaces)
    }
}
