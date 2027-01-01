import SparkMobile
import SwiftUI

// Both Spark and its share sheet use these.

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255, alpha: 1)
    }

    /// Follows the light, the dark and whether it stands on a sheet.
    static func tone(_ tone: Tone, dark other: Tone? = nil, raised: Tone? = nil, of palette: Palette) -> UIColor {
        let dark = other ?? tone, raised = raised ?? dark.raised
        // UIKit may ask for the colour away from the main thread.
        let lightInk = tone.color(palette, dark: false)
        let darkInk = dark.color(palette, dark: true)
        let raisedInk = raised.color(palette, dark: true)
        return UIColor { @Sendable traits in
            guard traits.userInterfaceStyle == .dark else { return lightInk }
            return traits.userInterfaceLevel == .elevated ? raisedInk : darkInk
        }
    }
}

extension Tone {
    func color(_ palette: Palette, dark: Bool) -> UIColor {
        if palette == .cloud {
            let value: (UInt32, UInt32)
            switch self {
            case .paper: value = (0xFAF8F2, 0x1B1D22)
            case .ink: value = (0x252521, 0xF4F3ED)
            case .muted: value = (0x67655D, 0xC0C2C8)
            case .rule: value = (0xE3DFD6, 0x373A41)
            case .side: value = (0xFFFEFA, 0x282B31)
            case .soft: value = (0xEEEAE4, 0x232732)
            case .signal: value = (0x1265D8, 0x6EAAFF)
            case .accent: value = (0x1758BB, 0x81B7FF)
            case .mark: value = (0xF4DFAD, 0x63512D)
            case .noted: value = (0xEBCB85, 0x7A6233)
            case .warm: value = (0xAC4427, 0xFFB89D)
            default: return UIColor(hex: hex(palette, dark: dark))
            }
            return UIColor(hex: dark ? value.1 : value.0)
        }
        return UIColor(hex: hex(palette, dark: dark))
    }
}

extension Color {
    static func tone(_ tone: Tone, dark: Tone? = nil, of palette: Palette) -> Color { Color(uiColor: .tone(tone, dark: dark, of: palette)) }
}

/// The switch of the system has no colour of its own for 「off」. This one has its size and its colours for both.
struct PaletteSwitch: ToggleStyle {
    let palette: Palette
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var still

    func makeBody(configuration: Configuration) -> some View {
        let on = configuration.isOn
        HStack(spacing: 12) {
            configuration.label.frame(maxWidth: .infinity, alignment: .leading)
            Capsule().fill(Color.tone(on ? .signal : .off, of: palette)).frame(width: 51, height: 31)
                .overlay(alignment: on ? .leading : .trailing) {
                    // For those who asked the system for more than a colour.
                    if UIAccessibility.isOnOffSwitchLabelsEnabled { Text(verbatim: on ? "I" : "O").font(.system(size: 13, weight: .semibold)).foregroundStyle(on ? .white : Color.tone(.ink, of: palette)).padding(.horizontal, on ? 13 : 8) }
                }
                .overlay(alignment: on ? .trailing : .leading) { Circle().fill(.white).shadow(color: .black.opacity(0.15), radius: 2, y: 1).padding(2) }
                .animation(still ? nil : .easeOut(duration: 0.18), value: on)
                .padding(.vertical, 7).padding(.leading, 8).contentShape(.rect).padding(.vertical, -7).padding(.leading, -8)
                .onTapGesture { configuration.isOn.toggle() }
                .gesture(DragGesture(minimumDistance: 8).onEnded { drag in
                    // A finger that scrolls the page may start here.
                    if abs(drag.translation.width) > abs(drag.translation.height) { configuration.isOn = drag.translation.width > 0 }
                })
                .sensoryFeedback(.selection, trigger: on)
        }
        .opacity(enabled ? 1 : 0.4)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch) }
    }
}

extension View {
    /// A form with the page and the ink of the palette. The system would draw a grey page with black or white words.
    func formPage(_ palette: Palette) -> some View {
        foregroundStyle(Color.tone(.ink, of: palette)).buttonStyle(FormButton(palette: palette))
            .scrollContentBackground(.hidden).background(Color.tone(.paper, of: palette))
    }
}

/// The colour of the forms would reach the buttons too. Everything else about them stays, such as the whole row that can be tapped.
private struct FormButton: PrimitiveButtonStyle {
    let palette: Palette
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        Button(configuration)
            .foregroundStyle(configuration.role == .destructive ? Color.red : .tone(enabled ? .accent : .muted, of: palette))
            .opacity(enabled ? 1 : 0.6)
    }
}
