import AppKit
import SwiftUI

enum Theme {
    static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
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
    @MainActor static var paper: Color { adaptive(PaletteSelection.app.value.paper, 0x202227) }
    @MainActor static var sidebar: Color { adaptive(PaletteSelection.app.value.sidebar, 0x191B20) }
    @MainActor static var ink: Color { adaptive(PaletteSelection.app.value.ink, 0xEBEBEE) }
    @MainActor static var muted: Color { adaptive(PaletteSelection.app.value.muted, 0xB6BAC2) }
    @MainActor static var accent: Color { PaletteSelection.app.value.accentColor }
    static let signalBlue = adaptive(0x155BD7, 0x779CE0)
    static let controlBlue = adaptive(0x076AEB, 0x86B6FF)
    static let onControl = adaptive(0xFFFFFF, 0x202227)
    @MainActor static var soft: Color { adaptive(PaletteSelection.app.value.soft, 0x363A40) }
    @MainActor static var rule: Color { adaptive(PaletteSelection.app.value.rule, 0x40444B) }
    /// The edge of a text box. On a dark card it has to stand out more than a rule.
    @MainActor static var field: Color { adaptive(PaletteSelection.app.value.rule, 0x676D77) }
    @MainActor static var selection: Color { adaptive(PaletteSelection.app.value.selection, 0x363A40) }
    static let gold = adaptive(0x914B29, 0xF3B48C)
    static let mark = adaptive(0xF4DFAD, 0x63512D)
    /// Marked words that have a note.
    static let noted = adaptive(0xEBCB85, 0x7A6233)
    /// The dot before a quoted highlight.
    static let dot = adaptive(0xE3B84F, 0xC79F45)
    /// The grey of the row under the pointer, and of a comment. A tint of the ink shows on the paper of every palette.
    @MainActor static var hover: Color { ink.opacity(0.045) }
    @MainActor static var comment: Color { ink.opacity(0.06) }
}

extension NSFont {
    /// Georgia for Latin letters and digits. On its own it would set Chinese in 宋体; the titles beside it are in 苹方.
    static func latinSerif(_ name: String, _ size: CGFloat) -> NSFont {
        let chinese = NSFontDescriptor(fontAttributes: [.name: name.hasSuffix("Bold") ? "PingFangSC-Semibold" : "PingFangSC-Regular"])
        let face = NSFontDescriptor(fontAttributes: [.name: name, .cascadeList: [chinese]])
        return NSFont(descriptor: face, size: size) ?? .systemFont(ofSize: size)
    }
}

extension Font {
    static func latinSerif(_ name: String, _ size: CGFloat) -> Font { Font(NSFont.latinSerif(name, size)) }
}

extension View {
    /// Keep the native keyboard, accessibility and disabled behavior of Picker.
    func secondaryPicker() -> some View {
        tint(nil)
            .foregroundStyle(.primary)
    }
}

extension View {
    func stretchPicker() -> some View { modifier(SubscriptionPickerStyle()) }
}

private struct SubscriptionPickerStyle: ViewModifier {
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content.buttonSizing(.flexible)
                .background(scheme == .light ? Theme.languageSelection : Color.clear, in: RoundedRectangle(cornerRadius: 6))
        } else {
            content
        }
    }
}
