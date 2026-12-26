import Foundation

/// The titles that are given when a person or a page gave none, as Spark 1.0 gives them.
public enum DefaultTitle {
    /// For a note: its first line that says something, without the marks at its start, 30 characters at most. Empty when nothing is left.
    public static func note(_ text: String) -> String {
        let plain = text.split(whereSeparator: \.isNewline).lazy.map { line in
            line.drop { "#>*- \t".contains($0) }.replacing(/\[\^note-\d+\]|==|\*\*/, with: "").trimmingCharacters(in: .whitespaces)
        }.first { !$0.isEmpty } ?? ""
        return String(String.UnicodeScalarView(plain.unicodeScalars.prefix(30))).trimmingCharacters(in: .whitespaces)
    }

    /// For a link: the host without 「www.」 and the path, without the query and a slash at the end. Nil when there is no host.
    public static func link(_ address: String) -> String? {
        guard let parts = URLComponents(string: address), var host = URL(string: address)?.host()?.lowercased(), !host.isEmpty else { return nil }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        var path = parts.path
        while path.hasSuffix("/") { path.removeLast() }
        return String(String.UnicodeScalarView((host + path).unicodeScalars.prefix(200)))
    }

    /// Whether the title only stands in for one, so that the title of the page may take its place.
    public static func standsFor(_ address: String, _ title: String) -> Bool {
        // Before this, the host alone stood in.
        title == address || title == link(address) || title == URL(string: address)?.host()
    }
}
