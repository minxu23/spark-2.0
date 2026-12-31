import Foundation
import Observation

/// The four colour sets. Their names and values are those of the Mac.
public enum Palette: String, Codable, Sendable, CaseIterable, Identifiable {
    case cloud, pine, ocean, forest

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .cloud: "云卷天青"
        case .pine: "松风白露"
        case .ocean: "星河入海"
        case .forest: "雨过山林"
        }
    }
}

/// How articles look on this device. The ranges and defaults are those of the Mac and the Web, which starts with the system type.
public struct ReadingStyle: Codable, Sendable, Equatable {
    public enum Sheet: String, Codable, Sendable, CaseIterable { case theme, cloud, white, warm, night }
    public enum Level: String, Codable, Sendable, CaseIterable {
        case small, normal, large

        public var scale: Double { switch self { case .small: 0.85; case .normal: 1; case .large: 1.2 } }
        public var gap: Double { switch self { case .small: 0.55; case .normal: 1; case .large: 1.55 } }
    }

    public static let systemFont = "system"
    /// 霞鹜文楷, which comes with the app. The face of the text until another one is chosen.
    public static let textFont = "LXGWWenKai-Regular"
    public static let sizes = 10.0...24.0
    public static let lines = 1.35...2.5
    public static let widths = 480.0...920.0
    public static let margins = 12.0...48.0

    public var body = Self.textFont
    public var heading = Self.systemFont
    public var size = 18.0
    public var line = 1.80
    public var width = 666.0
    public var margin = 21.0 { didSet { followsShelfMargin = false } }
    public private(set) var followsShelfMargin = true

    public mutating func resetMargin() {
        margin = Self().margin
        followsShelfMargin = true
    }

    public func resolvedMargin(_ shelf: Double) -> Double {
        followsShelfMargin ? shelf : margin
    }
    public var headings = Level.normal
    public var gaps = Level.normal
    public var customGap: Double?
    public var paragraphGap: Double { customGap ?? gaps.gap }
    public var justified = false
    /// Headings in the colour of the theme.
    public var tinted = false
    public var sheet = Sheet.theme

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case body, heading, size, line, width, margin, followsShelfMargin, headings, gaps, customGap, justified, tinted, sheet
    }

    /// A value that is missing or out of range falls back on its own.
    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, _ value: T) -> T { (try? fields.decodeIfPresent(T.self, forKey: key)) ?? value }
        func number(_ key: CodingKeys, _ range: ClosedRange<Double>, _ value: Double) -> Double {
            min(range.upperBound, max(range.lowerBound, read(key, value)))
        }
        body = read(.body, body)
        heading = read(.heading, heading)
        // The old control went up to 32. Keep an intentional larger size until the reader changes it.
        let previous = read(.size, size)
        size = previous > Self.sizes.upperBound && previous <= 32 ? previous : number(.size, Self.sizes, size)
        line = number(.line, Self.lines, line)
        width = number(.width, Self.widths, width)
        margin = number(.margin, Self.margins, margin)
        followsShelfMargin = read(.followsShelfMargin, margin == Self().margin)
        headings = read(.headings, headings)
        gaps = read(.gaps, gaps)
        if fields.contains(.customGap) { customGap = number(.customGap, 0.25...2, gaps.gap) }
        justified = read(.justified, justified)
        tinted = read(.tinted, tinted)
        sheet = read(.sheet, sheet)
    }
}

/// Belongs to the device, not to an account.
@MainActor @Observable public final class Appearance {
    public var style: ReadingStyle { didSet { if style != oldValue { keep(style, "reading.style") } } }
    public var palette: Palette { didSet { if palette != oldValue { defaults.set(palette.rawValue, forKey: "appearance.palette") } } }
    /// Whether Spark follows the system into the dark.
    public var shade: Shade { didSet { if shade != oldValue { defaults.set(shade.rawValue, forKey: "appearance.shade") } } }
    @ObservationIgnored private let defaults: UserDefaults

    public enum Shade: String, CaseIterable, Sendable {
        case system, light, dark

        public var title: String { switch self { case .system: "跟随系统"; case .light: "浅色"; case .dark: "深色" } }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        var kept = defaults.data(forKey: "reading.style").flatMap { try? JSONDecoder().decode(ReadingStyle.self, from: $0) } ?? ReadingStyle()
        // Until 霞鹜文楷 became the face of the text, the system's was written down with any other change to the look, chosen or not.
        // It is taken for unchosen once; whatever is chosen from then on stays.
        if !defaults.bool(forKey: "reading.textFace") {
            if kept.body == ReadingStyle.systemFont {
                kept.body = ReadingStyle.textFont
                if let data = try? JSONEncoder().encode(kept) { defaults.set(data, forKey: "reading.style") }
            }
            defaults.set(true, forKey: "reading.textFace")
        }
        style = kept
        palette = defaults.string(forKey: "appearance.palette").flatMap(Palette.init(rawValue:)) ?? .cloud
        shade = defaults.string(forKey: "appearance.shade").flatMap(Shade.init(rawValue:)) ?? .system
    }

    private func keep(_ style: ReadingStyle, _ key: String) {
        if let data = try? JSONEncoder().encode(style) { defaults.set(data, forKey: key) }
    }
}
