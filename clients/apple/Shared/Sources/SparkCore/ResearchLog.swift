import Foundation

/// The log of a research project, as the phone and the Mac hand it to each other: one commit per line, known by its id.
///
/// Lines travel as they are written, so that nothing is lost that one side does not know yet. Records that both sides
/// changed are kept twice by `InvestmentProject`, and the person chooses one.
public enum ResearchLog {
    private struct Head: Decodable { let id: String }

    /// Nil for a line that is torn, broken or written by a newer version.
    public static func id(of line: Data) -> String? {
        guard let commit = try? JSONDecoder().decode(InvestmentCommit.self, from: line), commit.version == 1 else { return nil }
        return commit.id
    }

    /// Stands for the words of a line, which the Mac writes anew when passages of a withdrawn material are deleted.
    public static func mark(_ line: Data) -> String { String(InvestmentText.digest(String(decoding: line, as: UTF8.self)).prefix(16)) }

    /// The readable lines of a log by their ids, in the order in which they stand. The first of an id counts.
    public static func lines(_ data: Data) -> [(id: String, line: Data)] {
        var seen = Set<String>()
        return data.split(separator: 0x0A).compactMap { line in
            let line = Data(line)
            guard let id = id(of: line), seen.insert(id).inserted else { return nil }
            return (id, line)
        }
    }

    /// The log with those of `incoming` that it lacks. `replacing` also takes a line that reads otherwise, which only
    /// the side that rewrites lines is asked for. Every other line stays as it is, also one that cannot be read.
    /// Nil when nothing changes.
    public static func merge(_ data: Data, _ incoming: [Data], replacing: Bool) -> Data? {
        var lines = data.split(separator: 0x0A).map { Data($0) }
        var places = [String: Int]()
        for (index, line) in lines.enumerated() { if let id = id(of: line), places[id] == nil { places[id] = index } }
        var changed = false
        for line in incoming {
            guard !line.contains(0x0A), let id = id(of: line) else { continue }
            if let index = places[id] {
                guard replacing, lines[index] != line else { continue }
                lines[index] = line
            } else {
                places[id] = lines.count
                lines.append(line)
            }
            changed = true
        }
        return changed ? Data(lines.flatMap { $0 + [0x0A] }) : nil
    }
}
