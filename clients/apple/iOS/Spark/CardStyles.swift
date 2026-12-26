import SwiftUI

extension View {
    /// The blue card with light from above, whose words are white.
    func blueCard() -> some View {
        foregroundStyle(.white.opacity(0.8))
            .padding(.horizontal, 20).padding(.vertical, 18)
            .frame(maxWidth: .infinity, minHeight: 212, alignment: .topLeading)
            .background { ZStack { Color.noteCard; TopLight() }.clipShape(RoundedRectangle(cornerRadius: BlueTopMeasure.radius, style: .continuous)) }
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }

    /// A card with a thin edge, for an article in the list and for what was written after it.
    func noteBox() -> some View {
        frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 15).padding(.vertical, 14)
            .background(Color.noteBox, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.tone(.rule), lineWidth: 1) }
            .contentShape(.rect)
    }
}

extension Color {
    fileprivate static var noteBox: Color { Color(UIColor { UIColor(white: 1, alpha: $0.userInterfaceStyle == .dark ? 0.05 : 0.62) }) }
    /// The blue of the accent. In the dark, where the accent is light, it is taken down towards the page.
    static var noteCard: Color {
        Color(UIColor { traits in
            let accent = UIColor.tone(.accent, of: appearance.palette).resolvedColor(with: traits)
            guard traits.userInterfaceStyle == .dark else { return accent }
            var red = 0.0 as CGFloat, green = red, blue = red, alpha = red
            accent.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
            func mixed(_ one: CGFloat, _ under: CGFloat) -> CGFloat { one * 0.55 + under / 255 * 0.45 }
            return UIColor(red: mixed(red, 16), green: mixed(green, 18), blue: mixed(blue, 22), alpha: 1)
        })
    }
}
