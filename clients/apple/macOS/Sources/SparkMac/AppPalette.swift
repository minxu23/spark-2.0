import SwiftUI

enum AppPalette: String, CaseIterable, Identifiable {
    case cloud, pine, ocean, forest
    var id: String { rawValue }
    var title: String {
        switch self {
        case .cloud: "云卷天青"
        case .pine: "松风白露"
        case .ocean: "星河入海"
        case .forest: "雨过山林"
        }
    }
    var green: Bool { self == .pine || self == .forest }
    var paper: UInt32 { self == .ocean ? 0xF6F8FC : self == .forest ? 0xFCFDFD : 0xF0EEE9 }
    var sidebar: UInt32 { self == .ocean ? 0xEDF1F8 : self == .forest ? 0xEFF3F3 : 0xE6E4DE }
    var ink: UInt32 { self == .ocean ? 0x172842 : self == .forest ? 0x18292C : 0x292A28 }
    var muted: UInt32 { self == .ocean ? 0x586B84 : self == .forest ? 0x576E6A : 0x64635E }
    var rule: UInt32 { self == .ocean ? 0xDBE3EF : self == .forest ? 0xDCE6E3 : 0xD9D7D2 }
    var soft: UInt32 { self == .ocean || self == .forest ? 0xFFFFFF : 0xFBFAF6 }
    var selection: UInt32 { self == .ocean ? 0xE2EBFE : self == .forest ? 0xDCF1E9 : soft }
    var accent: UInt32 {
        switch self {
        case .cloud: 0x1A4394
        case .pine: 0x006E48
        case .ocean: 0x184A9D
        case .forest: 0x155B4E
        }
    }
    var control: UInt32 { green ? 0x008258 : 0x076AEB }
    var signalColor: Color { green ? Theme.green : Theme.signalBlue }
    var accentColor: Color { Theme.adaptive(accent, green ? 0x74DEB1 : 0x8DAEF0) }
    var controlColor: Color { Theme.adaptive(control, green ? 0x74DEB1 : 0x6D93D8) }
    var screenTint: Color? {
        switch self {
        case .cloud: Color(red: 41/255, green: 100/255, blue: 145/255)
        case .ocean: Color(red: 22/255, green: 75/255, blue: 126/255)
        default: nil
        }
    }
    func hex(_ value: UInt32) -> String { String(format: "#%06X", value) }
}

@MainActor @Observable final class PaletteSelection {
    static let app = PaletteSelection()
    var value: AppPalette = .cloud
}
