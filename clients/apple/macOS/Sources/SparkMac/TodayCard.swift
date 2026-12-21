import AppKit
import SwiftUI

struct TodayLine: Identifiable {
    let id: String
    let topic: String
    let text: String
    var flagged = false
    var isRisk: Bool {
        flagged || [topic, text].contains { value in
            ["风险预警", "风险提示", "【风险】", "⚠", "风险："].contains { value.hasPrefix($0) }
        }
    }
}

extension Article {
    func todayLines(headings: [String]) -> [TodayLine] {
        guard !headings.isEmpty else {
            let detail = summary.isEmpty || summary == title ? "" : summary
            return [TodayLine(id: id, topic: title, text: detail)]
        }
        var excerpts: [String:String] = [:]
        let visible = Set(headings)
        var pending: String?
        for section in sections {
            if let heading = Self.localHeading(section) {
                pending = visible.contains(heading.title) ? heading.title : nil
            } else if let topic = pending {
                pending = nil
                let first = String(section.prefix(180).prefix { !$0.isNewline })
                    .replacingOccurrences(of: "**", with: "")
                    .replacingOccurrences(of: #"^(原文要点|要点|摘要)[：:]\s*"#, with: "", options: .regularExpression)
                guard !first.hasPrefix("#"), !first.hasPrefix("- 来源"), !first.contains("]("),
                      !first.hasPrefix("```"), first != topic else { continue }
                excerpts[topic] = first
            }
        }
        return headings.map { TodayLine(id: $0, topic: $0, text: excerpts[$0] ?? "") }
    }
}

struct TodayCard: View {
    @Environment(ReaderPreferences.self) private var prefs
    @State private var expanded = false
    let lines: [TodayLine]
    let select: (TodayLine) -> Void
    var openAll: (() -> Void)?
    var markRead: (() -> Void)?
    var materialMenu: ((TodayLine) -> (String, () -> Void)?)?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(lines.prefix(expanded ? lines.count : 3)) { line in
                Button { select(line) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Circle()
                            .fill(line.isRisk ? Color(red: 1, green: 200/255, blue: 138/255) : .white.opacity(0.81))
                            .frame(width: 6, height: 6)
                            .alignmentGuide(.firstTextBaseline) { _ in 8 }
                            .accessibilityHidden(true)
                        (Text(verbatim: line.topic).bold() + Text(verbatim: line.text.isEmpty ? "" : "　" + line.text))
                            .font(prefs.briefFont(15, .regular)).lineSpacing(3).lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.vertical, 5)
                    .frame(minHeight: 40).contentShape(Rectangle())
                }.help(line.text.isEmpty ? line.topic : line.topic + "　" + line.text)
                .accessibilityLabel(line.isRisk ? "风险提示，" + line.topic : line.topic).accessibilityValue(line.text)
                .contextMenu {
                    if let (title, action) = materialMenu?(line) { Button(title, action: action) }
                }
            }
            if lines.count > 3 || openAll != nil || markRead != nil {
                HStack(spacing: 16) {
                    if lines.count > 3 {
                        Button(expanded ? "收起 ↑" : "另有 \(lines.count - 3) 条动态 ↓") { expanded.toggle() }
                    }
                    if let openAll { Button("打开全文", action: openAll) }
                    Spacer(minLength: 0)
                    if let markRead { Button("标为已读", action: markRead) }
                }.font(.callout).foregroundStyle(.white.opacity(0.94)).frame(minHeight: 30)
            }
        }
        .buttonStyle(.plain).multilineTextAlignment(.leading).foregroundStyle(.white)
        .padding(.horizontal, 22).padding(.top, 15).padding(.bottom, 10)
        .background { ThemeArtwork(palette: prefs.palette) }
        .clipShape(.rect(cornerRadius: 16))
    }
}

struct ThemeArtwork: View {
    let palette: AppPalette
    @MainActor static let images: [AppPalette:NSImage] = {
        var result: [AppPalette:NSImage] = [:]
        for p in AppPalette.allCases {
            if let file = Bundle.module.url(forResource: p.title, withExtension: "png", subdirectory: "ThemeArt") {
                result[p] = NSImage(contentsOf: file)
            }
        }
        return result
    }()

    var body: some View {
        GeometryReader { size in
            ZStack {
                Color(red: 0.05, green: 0.18, blue: 0.26)
                if let image = Self.images[palette] {
                    Image(nsImage: image).resizable().scaledToFill()
                        .frame(width: size.size.width, height: size.size.height, alignment: .trailing)
                        .clipped()
                }
                if let tint = palette.screenTint {
                    tint.blendMode(.screen)
                } else {
                    LinearGradient(colors: [.black.opacity(0.2), .clear], startPoint: .leading, endPoint: .trailing)
                }
            }.compositingGroup()
        }.accessibilityHidden(true)
    }
}
