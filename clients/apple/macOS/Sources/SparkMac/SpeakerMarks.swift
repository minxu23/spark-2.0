import Foundation
import SparkMobile

/// Names the speakers in the manuscript of an episode. Nothing else of the article changes.
enum SpeakerMarks {
    private static func section(_ markdown:String) -> (head:Substring, parts:[String])? {
        guard let heading = markdown.range(of:"\n## 整理稿\n") else { return nil }
        return (markdown[..<heading.upperBound], markdown[heading.upperBound...].components(separatedBy:"\n\n"))
    }
    private static func spoken(_ part:String) -> Bool {
        let text = part.trimmingCharacters(in:.whitespacesAndNewlines)
        return !text.isEmpty && !text.hasPrefix(">") && !text.hasPrefix("#")
    }

    /// The paragraphs as they were said, without the translations under them.
    static func paragraphs(_ markdown:String) -> [String] {
        section(markdown)?.parts.filter(spoken).map { $0.trimmingCharacters(in:.newlines) } ?? []
    }

    /// A name stands where another person begins to speak, before the paragraph and before its translation.
    static func marked(_ markdown:String, speakers:[String]) -> String {
        guard let (head,found) = section(markdown), found.filter(spoken).count == speakers.count else { return markdown }
        var parts = found, index = 0, last = "", pending:String?
        for (at,part) in found.enumerated() {
            let leading = String(part.prefix(while:\.isNewline)), text = String(part.dropFirst(leading.count))
            if spoken(part) {
                let name = speakers[index].filter { $0 != "*" && !$0.isNewline }
                index += 1
                pending = nil
                guard !name.isEmpty, name != last else { continue }
                last = name
                pending = name
                parts[at] = leading + "**" + name + "**：" + text
            } else if let name = pending, text.hasPrefix("> ") {
                parts[at] = leading + "> **" + name + "**：" + text.dropFirst(2)
                pending = nil
            }
        }
        return head + parts.joined(separator:"\n\n")
    }

    /// The article with its speakers named, or unchanged when they cannot be told. The title, the name of
    /// the show, the start of the article and the manuscript are what is sent.
    static func added(to markdown:String, ask: @escaping EpisodeSpeakers.Ask) async throws -> String {
        let paragraphs = paragraphs(markdown)
        guard !paragraphs.isEmpty, let end = markdown.range(of:"\n---\n") else { return markdown }
        let header = markdown[..<end.lowerBound].components(separatedBy:"\n")
        func field(_ name:String) -> String {
            guard let line = header.first(where:{ $0.hasPrefix(name + ": ") }) else { return "" }
            let value = String(line.dropFirst(name.count + 2))
            return (try? JSONDecoder().decode(String.self,from:Data(value.utf8))) ?? value
        }
        let lines = markdown[end.upperBound...].components(separatedBy:"\n")
        let title = lines.first { $0.hasPrefix("# ") }.map { String($0.dropFirst(2)) } ?? field("title")
        // What stands before the first section is the description of the episode.
        let preface = lines.prefix { !$0.hasPrefix("## ") }.joined(separator:"\n")
        guard let speakers = try await EpisodeSpeakers.label(title:title,show:field("source"),
            description:String(preface.prefix(3000)),paragraphs:paragraphs,ask:ask) else { return markdown }
        return marked(markdown,speakers:speakers)
    }
}
