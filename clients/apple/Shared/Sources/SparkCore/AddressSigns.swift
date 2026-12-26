import Foundation

/// A web address may hold `==`, as every address of a WeChat article does (`__biz=…==&mid=`). Those are no signs of
/// a highlight: two such addresses on one line would mark everything between them. Whoever looks for marks looks in
/// `hidden`, where the `=` of addresses is another character of the same UTF-16 length, and gets the words back with `shown`.
public enum AddressSigns {
    private static let stand = "\u{E010}"
    // The target of a link, or an address written out.
    private static let addresses = try! NSRegularExpression(
        pattern: #"(?<=\]\()<?(?:[^\s()<>]|\([^\s()]*\))+|https?://(?:[^\s<>\[\]()"'`\x{80}-\x{10FFFF}]|\([^\s()]*\))+"#)

    public static func hidden(_ text: String) -> String {
        guard text.contains("==") else { return text }
        let source = text as NSString, result = NSMutableString(string: text)
        for match in addresses.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            var range = match.range
            // `==` at the end of a written-out address closes a highlight around it.
            let found = source.substring(with: range)
            if found.hasPrefix("http"), found.hasSuffix("=="),
               range.location < 2 || source.substring(with: NSRange(location: range.location - 2, length: 2)) != "](" {
                range.length -= 2
            }
            result.replaceOccurrences(of: "=", with: stand, options: .literal, range: range)
        }
        return result as String
    }

    public static func shown(_ text: String) -> String { text.replacingOccurrences(of: stand, with: "=", options: .literal) }
}
