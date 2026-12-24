import Foundation

/// How long this copy of the app opens. A copy installed with a free Apple account stops after seven days.
public enum Installation {
    /// The profile is a signed container with a property list inside. The App Store removes it.
    public static func expiry(profile: Data) -> Date? {
        guard let start = profile.range(of: Data("<?xml".utf8)),
              let end = profile.range(of: Data("</plist>".utf8), in: start.lowerBound..<profile.endIndex),
              let fields = try? PropertyListSerialization.propertyList(from: Data(profile[start.lowerBound..<end.upperBound]), format: nil)
        else { return nil }
        return (fields as? [String: Any])?["ExpirationDate"] as? Date
    }

    public static let expiry: Date? = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision")
        .flatMap { try? Data(contentsOf: $0) }.flatMap(expiry(profile:))

    public static func endsSoon(_ expiry: Date?, at now: Date = Date()) -> Bool {
        expiry.map { $0.timeIntervalSince(now) < 2 * 86_400 } ?? false
    }
}
