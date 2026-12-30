import Foundation

/// An address that is itself the key, such as the member feed of a podcast. Whoever knows it can read as that member.
/// The rules of `PrivateAddress.kt` are the same.
public enum PrivateAddress {
    public static func looks(_ url: URL) -> Bool {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return true }
        if parts.user != nil || parts.password != nil || parts.queryItems?.contains(where: names) == true { return true }
        return path(parts).contains { $0.lowercased() == "private" || (!isYouTube(url) && isLong($0)) }
    }

    public static func looks(_ address: String) -> Bool { URL(string: address).map(looks) ?? false }

    static func isYouTube(_ url: URL) -> Bool {
        let host = (url.host ?? "").lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return host == "youtu.be" || host.hasSuffix(".youtu.be") || host == "youtube.com" || host.hasSuffix(".youtube.com")
    }

    public static func names(_ item: URLQueryItem) -> Bool {
        let name = item.name.lowercased().filter { $0.isLetter || $0.isNumber }
        return !(item.value ?? "").isEmpty && (["auth", "key", "sig", "pass", "pwd", "hash", "authorization"].contains(name)
            || ["token", "secret", "signature", "password", "authkey", "apikey", "accesskey", "privatekey", "credential"].contains { name.hasSuffix($0) })
    }

    public static func path(_ parts: URLComponents) -> [String] {
        parts.path.split(separator: "/").map { ["rss", "xml", "atom"].contains(($0 as NSString).pathExtension.lowercased()) ? ($0 as NSString).deletingPathExtension : String($0) }
    }

    /// A long run of letters and digits. Titles in an address have hyphens, public hosts use shorter names or a UUID.
    public static func isLong(_ part: String) -> Bool {
        part.count >= 32 && UUID(uuidString: part) == nil && part.contains(where: \.isNumber) && part.contains(where: \.isLetter)
            && part.count(where: { $0 == "-" }) <= part.count / 16
    }
}
