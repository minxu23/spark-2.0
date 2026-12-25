import Foundation

/// JSON that somebody else wrote: a feed, a file of captions, an answer of a model.
public enum ForeignJSON {
    /// What is refused is as good as unreadable. The system reads objects inside of objects until its stack ends, which ends the app:
    /// a few hundred of them are enough away from the main thread. No real file comes near this limit.
    static let deepest = 200

    public static func object(_ data: Data) throws -> Any {
        guard isShallow(data) else { throw CocoaError(.propertyListReadCorrupt) }
        return try JSONSerialization.jsonObject(with: data)
    }

    private static func isShallow(_ data: Data) -> Bool {
        var depth = 0, isText = false, isEscaped = false
        for byte in data {
            // The system also reads UTF-16, where these signs could not be told from others. JSON is UTF-8, which has no such byte.
            if byte == 0 { return false }
            if isText {
                if isEscaped { isEscaped = false } else if byte == UInt8(ascii: "\\") { isEscaped = true } else if byte == UInt8(ascii: "\"") { isText = false }
                continue
            }
            switch byte {
            case UInt8(ascii: "\""): isText = true
            case UInt8(ascii: "{"), UInt8(ascii: "["):
                depth += 1
                if depth > deepest { return false }
            case UInt8(ascii: "}"), UInt8(ascii: "]"): depth -= 1
            default: break
            }
        }
        return true
    }
}
