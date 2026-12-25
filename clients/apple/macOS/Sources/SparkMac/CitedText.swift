import SwiftUI

/// Text from a model. Its numbers lead to the sources.
struct CitedText: View {
    enum Block: Equatable {
        case heading(Int, String), paragraph(String), item(String, String), quote(String), table([[String]]), rule
    }

    @Environment(ReaderPreferences.self) private var prefs
    let blocks: [Block]
    /// The numbers that lead somewhere, and what each of them opens.
    let numbers: Set<String>
    let open: (String) -> Void

    init(_ text: String, numbers: Set<String>, open: @escaping (String) -> Void) {
        blocks = Self.blocks(text)
        self.numbers = numbers
        self.open = open
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(blocks.indices, id: \.self) { view(blocks[$0]) }
        }
        .textSelection(.enabled)
        .environment(\.openURL, OpenURLAction { url in
            if url.scheme == "spark-cite" {
                open(url.absoluteString.replacing("spark-cite:", with: ""))
                return .handled
            }
            return ["http", "https"].contains(url.scheme?.lowercased() ?? "") ? .systemAction : .discarded
        })
    }

    @ViewBuilder private func view(_ block: Block) -> some View {
        switch block {
        case .heading(let level, let text):
            Text(styled(text)).font(.system(size: level < 3 ? 20 : 17, weight: .bold)).padding(.top, 14).accessibilityAddTraits(.isHeader)
        case .paragraph(let text):
            words(text)
        case .item(let mark, let text):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(mark).font(.system(size: 17).monospacedDigit()).foregroundStyle(Theme.muted)
                words(text)
            }
        case .quote(let text):
            words(text).foregroundStyle(Theme.muted).padding(.leading, 16)
        case .table(let rows):
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 20, verticalSpacing: 10) {
                ForEach(rows.indices, id: \.self) { row in
                    GridRow {
                        ForEach(rows[row].indices, id: \.self) { cell in
                            Text(styled(rows[row][cell])).font(.system(size: 14.5, weight: row == 0 ? .semibold : .regular)).lineSpacing(4)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Theme.rule.frame(height: 1).gridCellUnsizedAxes(.horizontal)
                }
            }
        case .rule: Theme.rule.frame(height: 1)
        }
    }

    private func words(_ text: String) -> some View {
        Text(styled(text)).font(.system(size: 17)).lineSpacing(9).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func styled(_ text: String) -> AttributedString {
        let marked = Self.linked(text, numbers: numbers)
        var result = (try? AttributedString(markdown: marked, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
        for run in result.runs where run.link?.scheme == "spark-cite" {
            result[run.range].font = .system(size: 12, weight: .semibold)
            result[run.range].baselineOffset = 5
            result[run.range].foregroundColor = prefs.accent
        }
        return result
    }

    private static let number = try! NSRegularExpression(pattern: #"\[(?:资料)?(\d+(?:\.\d+)?)\](?!\()"#)

    /// `[2]` becomes a link when there is a source 2. Other numbers stay as they are.
    static func linked(_ text: String, numbers: Set<String>) -> String {
        let whole = text as NSString
        var result = "", position = 0
        for match in number.matches(in: text, range: NSRange(location: 0, length: whole.length)) {
            let name = whole.substring(with: match.range(at: 1))
            guard numbers.contains(name) else { continue }
            result += whole.substring(with: NSRange(location: position, length: match.range.location - position))
            result += "[ \(name)](spark-cite:\(name))"
            position = match.range.location + match.range.length
        }
        return result + whole.substring(from: position)
    }

    private static let ordered = try! NSRegularExpression(pattern: #"^(\d{1,3})[.)、]\s+"#)

    static func blocks(_ text: String) -> [Block] {
        var result = [Block](), table = [[String]](), paragraph = [String]()
        func finish() {
            if !paragraph.isEmpty { result.append(.paragraph(paragraph.joined(separator: "\n"))) }
            if !table.isEmpty { result.append(.table(table)) }
            (paragraph, table) = ([], [])
        }
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("|"), line.count > 1 {
                if !paragraph.isEmpty { finish() }
                let cells = line.dropFirst().dropLast(line.hasSuffix("|") ? 1 : 0).components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
                // The line of dashes only divides the head from the rows.
                if !cells.allSatisfy({ !$0.isEmpty && $0.allSatisfy { "-:".contains($0) } }) { table.append(cells) }
                continue
            }
            if !table.isEmpty { finish() }
            let level = line.prefix { $0 == "#" }.count
            if line.isEmpty { finish() }
            else if (1...6).contains(level), line.dropFirst(level).first == " " {
                finish()
                result.append(.heading(level, line.dropFirst(level).trimmingCharacters(in: .whitespaces)))
            } else if ["---", "***", "___"].contains(line) {
                finish()
                result.append(.rule)
            } else if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("• ") {
                finish()
                result.append(.item("•", line.dropFirst(2).trimmingCharacters(in: .whitespaces)))
            } else if line.hasPrefix(">") {
                finish()
                result.append(.quote(line.dropFirst().trimmingCharacters(in: .whitespaces)))
            } else if let match = ordered.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) {
                finish()
                let whole = line as NSString
                result.append(.item(whole.substring(with: match.range(at: 1)) + ".", whole.substring(from: match.range.length)))
            } else { paragraph.append(line) }
        }
        finish()
        return result
    }
}
