import Foundation

extension ResearchPipeline {
    /// Only explicit prose fields may have literal quotes restored. No edits to keys,
    /// numbers, proof snippets, IDs, nesting, or already well-formed JSON.
    static func escapeProse(_ raw: String, reviewLabels:Bool = false) -> String? {
        guard raw.utf8.count <= 256_000,
              (try? JSONSerialization.jsonObject(with:Data(raw.utf8),options:.fragmentsAllowed)) == nil
        else { return nil }
        let bytes = Array(raw.utf8)
        var output = [UInt8](), quoted = false, prose = false, changed = false
        var i = 0, start = 0
        func whitespace(_ b:UInt8) -> Bool { b == 32 || b == 9 || b == 10 || b == 13 }
        var reason = false
        func afterReviewLabel(_ at:Int) -> Bool {
            guard reviewLabels, reason else { return false }
            var p = at
            while p > start+1, bytes[p-1] >= 48, bytes[p-1] <= 57 { p -= 1 }
            guard p < at, p > start+1 else { return false }
            return bytes[p-1] == 69 || bytes[..<p].suffix(3).elementsEqual("句".utf8)
        }
        func proseStart(_ at:Int) -> Bool {
            reason = false
            var p = at
            while p > 0 && whitespace(bytes[p-1]) { p -= 1 }
            guard p > 0, bytes[p-1] == 58 else { return false }
            p -= 1
            while p > 0 && whitespace(bytes[p-1]) { p -= 1 }
            let field = bytes[..<p]
            reason = field.suffix(8).elementsEqual("\"reason\"".utf8)
            return field.suffix(6).elementsEqual("\"text\"".utf8) || field.suffix(7).elementsEqual("\"title\"".utf8)
                || field.suffix(7).elementsEqual("\"issue\"".utf8)
                || reason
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
                } else if prose && i > 0 && (i == start+1 || bytes[i-1] >= 128 || afterReviewLabel(i)) && i+1 < bytes.count &&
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

    /// Some backends omit the array around a single response. Only a
    /// one-item job may accept this shape. Callers still validate all IDs.
    func directedRows<T:Decodable>(_ type:T.Type, _ raw:String, expected:Int) throws -> [T] {
        if expected == 1, let only = try? proseAnswer(type,raw) { return [only] }
        return try proseAnswer([T].self,raw)
    }

    func proseAnswer<T:Decodable>(_ type:T.Type, _ raw:String) throws -> T {
        do { return try parsed(type,raw) }
        catch {
            let isDirected = policy == .directed || policy == .convergent || policy == .atomic
            if isDirected, let json = ResearchEnvelope.unique(raw),
               let value = try? parsed(type,json) { return value }
            if isDirected, type == DirectedChapter.self {
                // A surplus quote after a bare integer, before the next key.
                let clean = raw.replacing(/"chapter"\s*:\s*([1-9])"\s*,\s*"title"\s*:/) { m in
                    "\"chapter\":"+m.1+",\"title\":"
                }
                if clean != raw, let value = try? parsed(type,clean) { return value }
            }
            let stripped = raw.split(separator:"\n").filter { !$0.hasPrefix("```") }.joined(separator:"\n")
            guard let corrected = Self.escapeProse(stripped,reviewLabels:isDirected) else { throw error }
            return try parsed(type,corrected)
        }
    }
}
