import Foundation
import SparkCore
import SparkMobile

/// Writes what was done on a phone into the text of a file, in the form that Spark 1.0 uses: tags in the head,
/// notes of marks at the end, and the thoughts in a section of their own.
/// Every function gives nil when the place is not certain, and changes nothing else in the file.
enum PersonalEdit {
    // MARK: Tags

    static func tags(_ file: String, adding: [String], removing: [String]) -> String? {
        var lines = file.components(separatedBy: "\n")
        func line(_ tags: [String]) -> String? {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .withoutEscapingSlashes
            return (try? encoder.encode(tags)).map { "tags: " + String(decoding: $0, as: UTF8.self) }
        }
        guard !file.contains("\r") else { return nil }
        guard lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") else {
            // A rule at the beginning would become the end of a new head.
            guard lines.first != "---" else { return nil }
            if adding.isEmpty { return file }
            return line(adding).map { "---\n\($0)\n---\n\n" + file }
        }
        let places = (1..<end).filter { lines[$0].hasPrefix("tags:") }
        guard places.count <= 1 else { return nil }
        guard let place = places.first else {
            if !adding.isEmpty { guard let new = line(adding) else { return nil }; lines.insert(new, at: end) }
            return lines.joined(separator: "\n")
        }
        // Written in another way, which this does not take apart.
        guard let old = try? JSONDecoder().decode([String].self, from: Data(lines[place].dropFirst(5).utf8)) else { return nil }
        let kept = old.filter { !removing.contains($0) }
        guard let new = line(kept + adding.filter { !kept.contains($0) }) else { return nil }
        lines[place] = new
        return lines.joined(separator: "\n")
    }

    // MARK: Thoughts

    /// `old` and `new` are the thoughts as the phone has them. More than the section of the file may stand in them, such as a remark.
    static func reflection(_ file: String, from old: String, to new: String) -> String? {
        guard !file.contains("\r"), !new.components(separatedBy: "\n").contains(where: { $0.hasPrefix("## ") || $0.hasPrefix("[^note-") || $0.hasPrefix("```") || $0.hasPrefix("~~~") }) else { return nil }
        var lines = file.components(separatedBy: "\n")
        let code = isCode(lines), after = lines.indices.last { !code[$0] && lines[$0].hasPrefix("[阅读原文](") } ?? -1
        let isNote = { (index: Int) in !code[index] && lines[index].hasPrefix("[^note-") }
        if let start = lines.indices.last(where: { $0 > after && !code[$0] && lines[$0].trimmingCharacters(in: .whitespaces) == "## 读后感" }) {
            let end = lines[(start + 1)...].firstIndex { $0.hasPrefix("## ") || $0.hasPrefix("[^note-") } ?? lines.endIndex
            let words = lines[(start + 1)..<end].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            guard let own = part(words, of: old, in: new) else { return nil }
            lines.replaceSubrange(start..<end, with: own.isEmpty ? [] : ["## 读后感", "", own, ""])
            return lines.joined(separator: "\n")
        }
        guard let own = part("", of: old, in: new) else { return nil }
        guard !own.isEmpty else { return file }
        // In front of the notes, which stand at the end.
        var end = lines.endIndex
        while end > 0, lines[end - 1].allSatisfy(\.isWhitespace) || isNote(end - 1) { end -= 1 }
        guard end > after else { return nil }
        lines.insert(contentsOf: ["", "## 读后感", "", own], at: end)
        return lines.joined(separator: "\n")
    }

    /// What `words`, a part of `old`, has become in `new`. Nil when something beside it was changed too.
    private static func part(_ words: String, of old: String, in new: String) -> String? {
        var front = old, back = ""
        if !words.isEmpty {
            let found = old.ranges(of: words)
            guard found.count == 1 else { return nil }
            (front, back) = (String(old[..<found[0].lowerBound]), String(old[found[0].upperBound...]))
        }
        guard new.count >= front.count + back.count, new.hasPrefix(front), new.hasSuffix(back) else { return nil }
        return String(new.dropFirst(front.count).dropLast(back.count)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Marks in the file

    private nonisolated(unsafe) static let mark = /==([^= \t\n](?:(?:=?[^=\n])*=?[^= \t\n])?)==((?:\[\^note-\d+\])*)/

    /// Another note for a mark, or nil to take the mark away. `key` is the one of `MacShare.State.Mark`.
    static func mark(_ file: String, key: String, note: String?) -> String? {
        guard !file.contains("\r"), key.hasPrefix(MacShare.State.inline) else { return nil }
        var lines = AddressSigns.hidden(file).components(separatedBy: "\n"), same = [String: Int]()
        let code = isCode(lines)
        var found: (line: Int, range: Range<String.Index>, words: String, numbers: [String])?
        for index in lines.indices where !code[index] && lines[index].contains("==") {
            // Between ticks it is code, and a longer run of the signs is something else. Neither is worth a guess.
            if lines[index].contains("`") || lines[index].contains("===") { return nil }
            for one in lines[index].matches(of: mark) {
                let quote = ArticleText.plain(AddressSigns.shown(String(one.1))), order = same[quote, default: 0]
                same[quote] = order + 1
                guard MacShare.State.inline + SparkTransport.fingerprint(Data(quote.utf8)).prefix(16) + ":\(order)" == key else { continue }
                found = (index, one.range, String(one.1), one.2.matches(of: /note-(\d+)/).map { String($0.1) })
            }
        }
        guard let found else { return nil }
        func definition(_ number: String) -> [Int] { lines.indices.filter { !code[$0] && lines[$0].hasPrefix("[^note-\(number)]:") } }
        // A note that belongs to two marks, or that is written twice.
        guard found.numbers.allSatisfy({ number in definition(number).count <= 1 && file.ranges(of: "[^note-\(number)]").count <= 2 }), found.numbers.count <= 1 else { return nil }
        let place = found.numbers.first.flatMap { definition($0).first }
        guard let note else {
            lines[found.line].replaceSubrange(found.range, with: found.words)
            if let place { lines.remove(at: place) }
            return AddressSigns.shown(lines.joined(separator: "\n"))
        }
        let words = note.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        if let number = found.numbers.first, let place {
            if words.isEmpty {
                lines[found.line].replaceSubrange(found.range, with: "==\(found.words)==")
                lines.remove(at: place)
            } else { lines[place] = "[^note-\(number)]: " + words }
            return AddressSigns.shown(lines.joined(separator: "\n"))
        }
        guard found.numbers.isEmpty else { return nil }
        guard !words.isEmpty else { return file }
        let number = (file.matches(of: /\[\^note-(\d+)\]/).compactMap { Int($0.1) }.max() ?? 0) + 1
        lines[found.line].replaceSubrange(found.range, with: "==\(found.words)==[^note-\(number)]")
        while lines.last?.allSatisfy(\.isWhitespace) == true { lines.removeLast() }
        if lines.last?.hasPrefix("[^note-") != true { lines.append("") }
        return AddressSigns.shown((lines + ["[^note-\(number)]: " + words, ""]).joined(separator: "\n"))
    }

    /// Which lines stand in a block of code, as `PhoneText` sees them.
    private static func isCode(_ lines: [String]) -> [Bool] {
        var fence: String?
        return lines.map { line in
            if let open = fence {
                if line.trimmingCharacters(in: .whitespaces).hasPrefix(open) { fence = nil }
                return true
            }
            guard let start = line.prefixMatch(of: /\ {0,3}(`{3,}|~{3,})/) else { return false }
            fence = String(start.1)
            return true
        }
    }
}
