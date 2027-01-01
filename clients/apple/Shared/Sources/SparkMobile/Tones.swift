/// What a colour is for on phones and tablets. The Mac and the Web have their own.
public enum Tone: String, CaseIterable, Sendable {
    /// The page, and a sheet over it.
    case paper, sheet
    /// Buttons, what is chosen, fields for a search.
    case side
    /// Cards, and the bars and buttons that float over the page.
    case soft, bar
    case ink, muted, rule
    /// Words that can be tapped.
    case accent
    /// How far something is, and a switch that is on.
    case signal
    /// A switch that is off.
    case off
    /// Lies under what the reader marked, and under what a search found.
    case mark, hit
    /// Lies under marked words that have a note.
    case noted
    /// Against something, or without a network.
    case warm
    /// The buttons beside a row.
    case swipe
    /// The chosen part of a segmented control.
    case segment

    /// The tables in `docs/产品规格/手机版新界面.md`, in the order of `Palette`. A test compares them.
    private var values: (light: [UInt32], dark: [UInt32]) {
        switch self {
        case .paper: ([0xF0EEE9, 0xF0EEE9, 0xEDF1F8, 0xEFF3F3], [0x202227, 0x202227, 0x111A2B, 0x13201F])
        case .sheet: ([0xF0EEE9, 0xF0EEE9, 0xEDF1F8, 0xEFF3F3], [0x2B2E34, 0x2B2E34, 0x1A253C, 0x1B2A28])
        case .side: ([0xE2E0D9, 0xE2E0D9, 0xDDE5F1, 0xDEE8E6], [0x363A40, 0x363A40, 0x293754, 0x2A3E3A])
        case .soft: ([0xFBFAF6, 0xFBFAF6, 0xFFFFFF, 0xFFFFFF], [0x2B2E34, 0x2B2E34, 0x1C2740, 0x1D2D2B])
        case .bar: ([0xFBFAF6, 0xFBFAF6, 0xFFFFFF, 0xFFFFFF], [0x363A40, 0x363A40, 0x293754, 0x2A3E3A])
        case .ink: ([0x292A28, 0x292A28, 0x172842, 0x18292C], [0xEBEBEE, 0xEBEBEE, 0xE6ECF6, 0xE5EEEB])
        case .muted: ([0x64635E, 0x64635E, 0x53657D, 0x536A66], [0xB6BAC2, 0xB6BAC2, 0xA8B5CA, 0xA6B9B4])
        case .rule: ([0xD9D7D2, 0xD9D7D2, 0xD3DCEA, 0xD3DFDC], [0x40444B, 0x40444B, 0x303E5A, 0x30443F])
        case .accent: ([0x1A4394, 0x006E48, 0x184A9D, 0x155B4E], [0x8DAEF0, 0x74DEB1, 0x8DAEF0, 0x74DEB1])
        case .signal: ([0x155BD7, 0x006E48, 0x155BD7, 0x006E48], [0x779CE0, 0x4FAE88, 0x779CE0, 0x4FAE88])
        case .off: ([0xC6C3BB, 0xC6C3BB, 0xB9C5D8, 0xB9C8C4], [0x50545C, 0x50545C, 0x485875, 0x465C56])
        case .mark: ([0xF4DFAD, 0xF4DFAD, 0xF4DFAD, 0xF4DFAD], [0x63512D, 0x63512D, 0x63512D, 0x63512D])
        case .noted: ([0xEBCB85, 0xEBCB85, 0xEBCB85, 0xEBCB85], [0x7A6233, 0x7A6233, 0x7A6233, 0x7A6233])
        case .hit: ([0xD5DFF0, 0xD0E4D9, 0xCFDDF6, 0xCDE6DC], [0x2F3F5E, 0x2A4A3D, 0x2F4675, 0x285043])
        case .warm: ([0x914B29, 0x914B29, 0x914B29, 0x914B29], [0xF3B48C, 0xF3B48C, 0xF3B48C, 0xF3B48C])
        case .swipe: ([0x1A4394, 0x006E48, 0x184A9D, 0x155B4E], [0x33507F, 0x2C6650, 0x33507F, 0x2C6650])
        case .segment: ([0xFFFFFF, 0xFFFFFF, 0xFFFFFF, 0xFFFFFF], [0x4A4E56, 0x4A4E56, 0x3A4B6D, 0x3B534D])
        }
    }

    /// Red, green and blue in one number.
    public func hex(_ palette: Palette, dark: Bool) -> UInt32 {
        let place = Palette.allCases.firstIndex(of: palette)!
        return dark ? values.dark[place] : values.light[place]
    }

    /// On a sheet everything is one step lighter, because no shadow shows in the dark.
    public var raised: Tone {
        switch self {
        case .paper: .sheet
        case .soft: .side
        case .side: .segment
        default: self
        }
    }
}
