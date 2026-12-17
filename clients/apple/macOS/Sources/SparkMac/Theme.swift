import AppKit
import SwiftUI

enum Theme {
    private static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let code = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: Double((code >> 16) & 255) / 255,
                           green: Double((code >> 8) & 255) / 255,
                           blue: Double(code & 255) / 255, alpha: 1)
        })
    }

    static let cloud = Color(red: 240/255, green: 238/255, blue: 233/255)
    static let night = Color(red: 32/255, green: 34/255, blue: 39/255)
    static let green = adaptive(0x006E48, 0x74DEB1)
    static let languageSelection = adaptive(0xFEFDFB, 0x42454B)
    static let paper = adaptive(0xF0EEE9, 0x202227)
    static let sidebar = adaptive(0xE6E4DE, 0x191B20)
    static let ink = adaptive(0x292A28, 0xEBEBEE)
    static let muted = adaptive(0x64635E, 0xB6BAC2)
    static let accent = adaptive(0x1A4394, 0x8DAEF0)
    static let signalBlue = adaptive(0x155BD7, 0x779CE0)
    static let controlBlue = adaptive(0x2050B0, 0x6D93D8)
    static let onControl = adaptive(0xFFFFFF, 0x202227)
    static let soft = adaptive(0xFBFAF6, 0x363A40)
    static let rule = adaptive(0xD9D7D2, 0x40444B)
    static let gold = adaptive(0x914B29, 0xF3B48C)
    static let mark = adaptive(0xF4DFAD, 0x63512D)
}
