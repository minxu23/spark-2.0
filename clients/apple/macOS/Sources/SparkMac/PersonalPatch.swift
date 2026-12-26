import Foundation
import SparkCore

/// Carries a change that was made on a phone back into the file of the library.
///
/// The phone has another form of the text: without the head of the file, without the signs of marks, with other names of pictures.
/// So the phone's text never takes the place of the file. Only the lines that were changed are looked up in the file and changed there.
/// Whoever calls this makes the phone's form of the result once more and compares it. If it is not what the phone has, the file stays as it was.
enum PersonalPatch {
    private struct Hunk {
        var old: Range<Int>
        var new: [String]
    }

    /// Nil when the place of a change is not certain.
    static func apply(from old: String, to new: String, in file: String) -> String? {
        guard !file.contains("\r") else { return nil }
        let before = old.components(separatedBy: "\n"), after = new.components(separatedBy: "\n")
        var lines = file.components(separatedBy: "\n")
        // The head of the file is not part of the text.
        let start = head(of: lines), keys = lines.map(key)
        // The phone's text begins and ends without the blanks that may stand in the file.
        func bare(_ line: String) -> String { line.trimmingCharacters(in: .whitespaces) }
        let places = pairs(before.map { bare(key($0)) }, keys[start...].map(bare)).mapValues { $0 + start }
        // From the end, so that the numbers of the lines above stay good.
        for hunk in hunks(before, after).reversed() {
            let changed = hunk.old.filter { !before[$0].allSatisfy(\.isWhitespace) }
            if changed.isEmpty {
                guard let place = gap(at: hunk.old.lowerBound, before, places, lines.count) else { return nil }
                lines.insert(contentsOf: hunk.new, at: place)
                continue
            }
            let found = changed.compactMap { places[$0] }
            guard found.count == changed.count, let first = found.first, let last = found.last,
                  // Nothing else may stand between them that the phone does not know of.
                  (first...last).allSatisfy({ found.contains($0) || lines[$0].allSatisfy(\.isWhitespace) }) else { return nil }
            var put = hunk.new
            for number in found where lines[number] != keys[number] {
                // Marks stand in this line. They stay if their words do.
                guard let marked = put.indices.lazy.compactMap({ index in remarked(lines[number], put[index]).map { (index, $0) } }).first else { return nil }
                put[marked.0] = marked.1
            }
            lines.replaceSubrange(first...last, with: put)
        }
        return lines.joined(separator: "\n")
    }

    private static func head(of lines: [String]) -> Int {
        guard lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") else { return 0 }
        return end + 1
    }

    private nonisolated(unsafe) static let mark = /==(?<words>[^= \t\n](?:(?:=?[^=\n])*=?[^= \t\n])?)==(?<note>\[\^[^\]\n]+\])?/

    /// A line without the signs of its marks.
    static func key(_ line: String) -> String {
        guard line.contains("==") else { return line }
        return AddressSigns.shown(AddressSigns.hidden(line).replacing(mark) { String($0.output.words) })
    }

    /// `line` with the marks of `old` around the same words. Nil when one of them is gone or stands there twice.
    private static func remarked(_ old: String, _ line: String) -> String? {
        var result = AddressSigns.hidden(line)
        for one in AddressSigns.hidden(old).matches(of: mark) {
            let words = String(one.output.words), found = result.ranges(of: words)
            guard found.count == 1 else { return nil }
            result.replaceSubrange(found[0], with: String(one.output.0))
        }
        return AddressSigns.shown(result)
    }

    /// Which line of the second text each line of the first one is.
    private static func pairs(_ one: [String], _ other: [String]) -> [Int: Int] {
        var removed = Set<Int>(), added = Set<Int>()
        for change in other.difference(from: one) {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): added.insert(offset)
            }
        }
        return Dictionary(uniqueKeysWithValues: zip(one.indices.filter { !removed.contains($0) }, other.indices.filter { !added.contains($0) }))
    }

    private static func hunks(_ old: [String], _ new: [String]) -> [Hunk] {
        let same = pairs(old, new).sorted { $0.key < $1.key } + [(key: old.count, value: new.count)]
        var result = [Hunk](), here = 0, there = 0
        for (one, other) in same {
            if one > here || other > there { result.append(Hunk(old: here..<one, new: Array(new[there..<other]))) }
            (here, there) = (one + 1, other + 1)
        }
        return result
    }

    /// Where new lines go that stand between two known ones.
    private static func gap(at line: Int, _ old: [String], _ places: [Int: Int], _ count: Int) -> Int? {
        if let above = (0..<line).last(where: { !old[$0].allSatisfy(\.isWhitespace) }) { return places[above].map { min($0 + (line - above), count) } }
        return (line..<old.count).first { !old[$0].allSatisfy(\.isWhitespace) }.flatMap { places[$0] }
    }
}
