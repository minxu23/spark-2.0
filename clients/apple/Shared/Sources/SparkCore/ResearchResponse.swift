import Foundation

extension ResearchPipeline {
    /// Only explicit prose fields may have literal quotes restored. No edits to keys,
    /// numbers, proof snippets, IDs, nesting, or already well-formed JSON.
    static func escapeProse(_ raw: String) -> String? {
        guard raw.utf8.count <= 256_000,
              (try? JSONSerialization.jsonObject(with:Data(raw.utf8),options:.fragmentsAllowed)) == nil
        else { return nil }
        let bytes = Array(raw.utf8)
        var output = [UInt8](), quoted = false, prose = false, changed = false
        var i = 0, start = 0
        func whitespace(_ b:UInt8) -> Bool { b == 32 || b == 9 || b == 10 || b == 13 }
        func proseStart(_ at:Int) -> Bool {
            var p = at
            while p > 0 && whitespace(bytes[p-1]) { p -= 1 }
            guard p > 0, bytes[p-1] == 58 else { return false }
            p -= 1
            while p > 0 && whitespace(bytes[p-1]) { p -= 1 }
            let field = bytes[..<p]
            return field.suffix(6).elementsEqual("\"text\"".utf8) || field.suffix(7).elementsEqual("\"title\"".utf8)
                || field.suffix(7).elementsEqual("\"issue\"".utf8)
                || field.suffix(8).elementsEqual("\"reason\"".utf8)
                || field.suffix(6).elementsEqual("\"task\"".utf8)
        }
        while i < bytes.count {
            let c = bytes[i]
            if quoted, c == 92 {
                guard i+1 < bytes.count else { return nil }
                output += bytes[i...i+1]
                i += 2
                continue
            }
            if c == 34 {
                if !quoted {
                    quoted = true
                    start = i
                    prose = proseStart(i)
                } else if prose && i > 0 && (i == start+1 || bytes[i-1] >= 128) && i+1 < bytes.count &&
                            !whitespace(bytes[i+1]) && ![44,125,93,58].contains(bytes[i+1]) {
                    // Paired quotes inside continuous Chinese prose, with no JSON punctuation inside.
                    var end = i+1
                    while end < bytes.count && bytes[end] != 34 {
                        guard end-i <= 240, bytes[end] >= 32,
                              ![44,58,91,92,93,123,125].contains(bytes[end]) else { return nil }
                        end += 1
                    }
                    guard end > i+1, end+1 < bytes.count, bytes[end+1] >= 128 else { return nil }
                    output += [92,34]
                    output += bytes[(i+1)..<end]
                    output += [92,34]
                    changed = true
                    i = end+1
                    continue
                } else { quoted = false }
            }
            if !quoted && c == 44 {
                var j = i+1
                while j < bytes.count && whitespace(bytes[j]) { j += 1 }
                guard j < bytes.count && bytes[j] != 93 && bytes[j] != 125 else { return nil }
            }
            output.append(c)
            i += 1
        }
        guard changed, !quoted, (try? JSONSerialization.jsonObject(with:Data(output))) != nil else { return nil }
        return String(decoding:output,as:UTF8.self)
    }

    func proseAnswer<T:Decodable>(_ type:T.Type, _ raw:String) throws -> T {
        do { return try parsed(type,raw) }
        catch {
            let stripped = raw.split(separator:"\n").filter { !$0.hasPrefix("```") }.joined(separator:"\n")
            guard let corrected = Self.escapeProse(stripped) else { throw error }
            return try parsed(type,corrected)
        }
    }
}
