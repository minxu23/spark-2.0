import Foundation

/// Accept a complete JSON value surrounded by prose. Ignore no conflicting
/// object, partial container or alternate answer. Keep every field byte intact.
public enum ResearchEnvelope {
    public static func unique(_ raw:String) -> String? {
        guard raw.utf8.count <= 256_000 else { return nil }
        let whole = raw.trimmingCharacters(in:.whitespacesAndNewlines)
        // One surplus closer after a complete top-level array cannot be a
        // second answer. Never repair missing closers or conflicting objects.
        if whole.hasPrefix("["), whole.hasSuffix("]}") {
            let array = String(whole.dropLast())
            if (try? JSONSerialization.jsonObject(with:Data(array.utf8))) is [Any] { return array }
        }
        let bytes = Array(raw.utf8)
        var stack = [UInt8](), start = 0, quoted = false, escaped = false
        var chosen:Data?, object:NSObject?
        for (i,c) in bytes.enumerated() {
            if quoted {
                if escaped { escaped = false }
                else if c == 92 { escaped = true }
                else if c == 34 { quoted = false }
                continue
            }
            if c == 34 && !stack.isEmpty { quoted = true; continue }
            if c == 91 || c == 123 {
                if stack.isEmpty { start = i }
                guard stack.count < 100 else { return nil }
                stack.append(c == 91 ? 93 : 125)
            } else if c == 93 || c == 125 {
                guard stack.popLast() == c else { return nil }
                if stack.isEmpty {
                    let data = Data(bytes[start...i])
                    guard let value = try? JSONSerialization.jsonObject(with:data) as? NSObject else { return nil }
                    if let object, !object.isEqual(value) { return nil }
                    chosen = data
                    object = value
                }
            }
        }
        guard stack.isEmpty, let chosen else { return nil }
        return String(decoding:chosen,as:UTF8.self)
    }
}
