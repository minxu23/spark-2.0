import SwiftUI

struct SquareCover: View {
    let title: String
    let size: CGFloat
    let index: Int
    let color: Color
    var year: String?
    let revealed: Bool
    #if os(macOS)
    @Environment(ReaderPreferences.self) private var prefs
    private var warm: Bool { prefs.palette == .cloud || prefs.palette == .pine }
    private func neutral(_ light: UInt32, _ dark: UInt32) -> Color { Theme.adaptive(light, dark) }
    #else
    @Environment(\.colorScheme) private var scheme
    private var warm: Bool { appearance.palette == .cloud || appearance.palette == .pine }
    private func neutral(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(uiColor: UIColor(hex: scheme == .dark ? dark : light))
    }
    #endif

    var body: some View {
        let paper = neutral(warm ? 0xE8E7E4 : 0xEFEFF0, 0x33353A)
        let text = neutral(warm ? 0x3E3E3B : 0x3B3C40, 0xEBEBEE)
        let line = neutral(warm ? 0x85847F : 0x85868A, 0x96989F)
        let edge = neutral(warm ? 0xDAD9D6 : 0xDEDEDF, 0x484B51)
        let shape = RoundedRectangle(cornerRadius: 8)
        let brightLine = Color(.sRGB, red: 244/255, green: 245/255, blue: 246/255, opacity: 0.84)
        ZStack {
            revealed ? color : paper
            GeometryReader { proxy in
                PodcastPattern(index: index, ink: revealed ? brightLine : line)
                    .offset(y: year == nil ? 0 : proxy.size.height * 0.13)
            }
                .mask {
                    if year != nil {
                        LinearGradient(colors: [.clear, .white], startPoint: UnitPoint(x: 0, y: 0.55),
                                       endPoint: UnitPoint(x: 0, y: 0.61))
                    } else { Color.white }
                }
            GeometryReader { proxy in
                let scale = proxy.size.width / 150
                VStack(alignment: .leading, spacing: 4 * scale) {
                    Text(verbatim: title)
                        .font(.system(size: size * scale, weight: .bold))
                        .lineLimit(year == nil && title.count <= 12 ? 1 : 2)
                        .minimumScaleFactor(year == nil ? 0.6 : 0.90)
                        .multilineTextAlignment(.leading)
                    if let year {
                        Text(year).font(.system(size: 14 * scale, weight: .medium).monospacedDigit()).opacity(revealed ? 1 : 0.86)
                    }
                }
                    .foregroundStyle(revealed ? Color.white : text)
                    .frame(maxWidth: .infinity, maxHeight: (year == nil ? 50 : 72) * scale, alignment: .topLeading)
                    .padding(12 * scale)
            }
        }
        .clipShape(shape)
        .overlay { shape.strokeBorder(revealed ? .black.opacity(0.08) : edge, lineWidth: 1) }
    }
}
