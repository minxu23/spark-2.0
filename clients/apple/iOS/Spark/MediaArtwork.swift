import SparkMobile
import SwiftUI

/// The pressed state belongs to the tile's button, including the caption below the square.
struct CoverPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.environment(\.coverPressed, configuration.isPressed)
    }
}

private extension EnvironmentValues {
    @Entry var coverPressed = false
}

struct MediaArtwork: View {
    let source: MediaIndex.Source
    let kind: MediaIndex.Kind
    var permanent = false
    @State private var hovered = false
    @Environment(\.coverPressed) private var pressed
    @Environment(\.accessibilityReduceMotion) private var still

    static func pattern(_ name: String, _ kind: MediaIndex.Kind) -> Int {
        guard kind == .podcast else { return MeetingArtwork.pattern(name) }
        switch name.lowercased().filter({ !$0.isWhitespace }) {
        case "声东击西": return 0
        case "硅谷101": return 1
        case "知行小酒馆": return 2
        case "科技早知道": return 3
        case "忽左忽右": return 4
        case "无人知晓": return 5
        case "semianalysis", "semianalysisweekly": return 6
        case "hubermanlab", "hubermanlabpodcast": return 7
        case "thediaryofaceo", "thediaryofaceowithstevenbartlett": return 8
        default: return 9 + name.utf8.reduce(0) { ($0 * 31 + Int($1)) % 60 }
        }
    }

    var body: some View {
        let name = source.series
        let index = Self.pattern(name, kind)
        let meeting = kind == .meeting
        let rgb = meeting ? MeetingArtwork.coverRGB(name) : PodcastCoverColor.approved(index) ?? PodcastCoverColor.fallback(name)
        let label = meeting ? MeetingCoverName.automatic(name) : nil
        let title = label?.text ?? (index == 8 ? "The Diary\nOf A CEO" : name.replacing(/\s+podcast$/.ignoresCase(), with: ""))
        let visible = permanent || hovered || pressed
        SquareCover(title: title, size: label?.size ?? (title.count > 12 ? 18 : title.count > 7 ? 20 : 24),
                    index: index, color: Color(uiColor: UIColor(hex: rgb)),
                    year: meeting ? (source.year.isEmpty ? "年份未知" : source.year + " 年") : nil, revealed: visible)
            .aspectRatio(1, contentMode: .fit)
            .animation(still ? nil : .easeOut(duration: 0.15), value: visible)
            .onHover { hovered = $0 }
            .accessibilityHidden(true)
    }
}

struct MediaLead: View {
    let lead: MediaIndex.Lead
    let source: MediaIndex.Source
    let kind: MediaIndex.Kind
    let compact: Bool
    let tablet: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let dark = scheme == .dark
        let accent = tablet ? Color.white : Color.tone(.accent)
        let control = Color(uiColor: UIColor(hex: [.forest, .pine].contains(appearance.palette) ? 0x008258 : 0x076AEB))
        let side: CGFloat = compact ? 128 : 182
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text(lead.resumed ? "接着读" : "最新发布").bold().fixedSize()
                Rectangle().frame(width: 1, height: 12).opacity(0.4)
                Text(verbatim: source.title).lineLimit(1)
            }
            .font(.meta)
            Text(verbatim: lead.item.title)
                .font(compact ? .headline : .title3.weight(.semibold))
                .lineLimit(typeSize.isAccessibilitySize ? nil : 3)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                Text(lead.resumed ? "继续阅读" : "开始阅读").bold()
                if let percent = lead.percent {
                    ProgressView(value: Double(percent), total: 100)
                        .tint(tablet ? .white : Color.tone(.signal)).frame(width: compact ? 60 : 90)
                    Text("\(percent)%").monospacedDigit()
                }
            }.font(.meta).foregroundStyle(accent)
        }
        .foregroundStyle(tablet ? Color.white : Color.tone(.ink))
        .padding(compact ? 17 : 22)
        .padding(.trailing, typeSize.isAccessibilitySize ? 0 : compact ? 60 : 122)
        .frame(maxWidth: .infinity, minHeight: tablet && !compact ? 158 : 142, alignment: .leading)
        .background(alignment: .trailing) {
            if !typeSize.isAccessibilitySize {
                PodcastPattern(index: MediaArtwork.pattern(source.series, kind), ink: accent, lead: true)
                    .frame(width: side, height: side)
                    .mask(LinearGradient(stops: [.init(color: .clear, location: 0),
                                                 .init(color: .white, location: 0.12)],
                                         startPoint: .leading, endPoint: .trailing))
                    .opacity(0.35).offset(x: compact ? 55 : 40)
            }
        }
        .background {
            if tablet {
                ZStack { Color.noteCard; TopLight() }
            } else {
                LinearGradient(stops: [
                    .init(color: control.opacity(dark ? 0.56 : 0.33), location: 0),
                    .init(color: accent.opacity(dark ? 0.54 : 0.19), location: 0.52),
                    .init(color: accent.opacity(dark ? 0.44 : 0.14), location: 1)
                ], startPoint: .leading, endPoint: .trailing)
                .background(dark ? Color.tone(.paper) : Color(uiColor: UIColor(hex: appearance.palette == .pine || appearance.palette == .cloud ? 0xFBFAF6 : 0xFFFFFF)))
            }
        }
        .clipShape(.rect(cornerRadius: 16))
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}
