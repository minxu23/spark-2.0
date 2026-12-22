import SwiftUI

/// Shows a whole article in pieces.
/// One Text with several hundred thousand characters would hold up the window.
struct LongText: View {
    let text: String
    /// Only for a direct child of a scroll view. A fixed-size container needs the whole height at once.
    var lazy = false
    static let piece = 2000

    var body: some View {
        if text.utf8.count <= Self.piece * 3 {
            Text(verbatim: text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        } else {
            let layout = lazy ? AnyView(LazyVStack(alignment: .leading, spacing: 0) { parts })
                : AnyView(VStack(alignment: .leading, spacing: 0) { parts })
            layout
        }
    }

    private var parts: some View {
        ForEach(Array(Self.pieces(text).enumerated()), id: \.offset) { _, part in
            Text(verbatim: part).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Breaks at line ends where possible. Joined with line breaks, whole lines give the text again.
    static func pieces(_ text: String) -> [String] {
        var result = [String]()
        var current = ""
        var length = 0
        func flush() {
            if length > 0 { result.append(current) }
            current = ""
            length = 0
        }
        for (index, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let size = line.count
            if length > 0, length + size > piece { flush() } else if index > 0, length > 0 { current += "\n"; length += 1 }
            if size > piece {
                var rest = line
                while !rest.isEmpty {
                    result.append(String(rest.prefix(piece)))
                    rest = rest.dropFirst(piece)
                }
            } else if size > 0 || length > 0 {
                current += line
                length += size
            } else {
                // An empty line at the start of a piece still takes its height.
                current = " "
                length = 1
            }
        }
        flush()
        return result
    }
}
