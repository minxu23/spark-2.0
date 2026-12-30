import SparkCore
import SparkMobile
import SwiftUI

/// What stands on the blue of 「今天」 under the title: the line of the day and today's brief.
struct TodayTopContent<Status: View>: View {
    @ViewBuilder let status: Status
    let edition: Edition?
    /// Nothing is here yet at all.
    let isBlank: Bool
    let read: (ShelfItem.Key) -> Void
    /// Whether the box to ask in stands below this.
    let hasBox: Bool
    /// While several rows are chosen nothing here opens.
    var isPicking = false

    @Environment(\.isPhone) private var isPhone
    @Environment(\.colorScheme) private var scheme
    @Environment(\.hasRail) private var hasRail
    /// Wide enough for the larger letters of the brief, which then make four lines as on a phone.
    @State private var isRoomy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            status.frame(minHeight: 20).padding(.top, !isPhone ? 3 : scheme == .dark ? 6 : 15)
            Group {
                if isBlank {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("还没有资料").lettered(.section)
                        Text("点＋添加订阅、链接或随手记，也可以在别的 App 里点「分享」收录。").lettered(.status).foregroundStyle(Color.onBlueFaint)
                    }
                } else if let edition {
                    Button { read(edition.item.key) } label: {
                        // Four lines. Where larger letters do not fit, they shrink by about a tenth, then the end is left out.
                        ViewThatFits(in: .vertical) {
                            brief(edition, shrunk: false).fixedSize(horizontal: false, vertical: true)
                            brief(edition, shrunk: true)
                        }
                        .frame(maxWidth: isRoomy ? 420 : .infinity, alignment: .topLeading)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).contentShape(.rect)
                    }
                    .buttonStyle(.plain).accessibilityLabel(name(edition.kind) + "，" + edition.words).accessibilityHint(edition.kind == .brief ? "打开今日简报" : "打开这一篇")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.top, isPhone ? 10 : 14)
            .disabled(isPicking)
        }
        // The box to ask in stands below, in its own place. Four lines and the box fill the card of a closed Duo.
        .padding(.bottom, hasBox ? (hasRail ? 8 : isPhone ? 10 : 14) : 0)
        .onGeometryChange(for: Bool.self) { $0.size.width >= 520 } action: { isRoomy = $0 }
    }

    private func brief(_ edition: Edition, shrunk: Bool) -> some View {
        // Four lines have to stand between the line of the day and the box.
        let lettering: Lettering = isRoomy ? .roomyBrief : hasRail ? .closedBrief : isPhone ? .brief : .wideBrief
        // Without a limit before it shrinks: four lines that end in 「…」 would count as fitting.
        return BriefWords(words: edition.words.isEmpty ? edition.item.title : edition.words, mark: (isRoomy ? 18 : 17) * (shrunk ? Self.shrink : 1))
            .lettered(lettering, scaled: shrunk ? Self.shrink : 1).multilineTextAlignment(.leading)
            .lineLimit(shrunk ? 4 : nil).truncationMode(.tail)
    }

    private static var shrink: CGFloat { 16 / 18 }

    private func name(_ kind: Edition.Kind) -> String {
        switch kind {
        case .brief: "今日简报"
        case .highlight: "最近一条划线"
        case .note: "最近一条随手记"
        }
    }
}

/// The box to ask in, at the lower edge of the blue of 「今天」.
struct TodayAsk: View {
    let ask: () -> Void
    var isPicking = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: ask) {
            HStack(spacing: 11) {
                Text("提问，或交代一件事").lettered(.field).foregroundStyle(Color.tone(.muted)).lineLimit(1).minimumScaleFactor(0.5)
                Spacer(minLength: 0)
                Image(systemName: "arrow.up").font(.system(size: 17, weight: .semibold)).foregroundStyle(Color.tone(scheme == .dark ? .paper : .soft))
                    .frame(width: 38, height: 38).background(Color.tone(.accent), in: Circle()).accessibilityHidden(true)
            }
            .padding(.leading, scheme == .dark ? BlueTopMeasure.textInset : 20).padding(.trailing, 7).frame(maxWidth: .infinity, minHeight: BlueTopMeasure.barHeight)
            .background(Color.askField, in: Capsule()).contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityHint("提问，或让 Spark 整理资料库").disabled(isPicking)
    }
}

/// The brief, where a number that points to a source stands in a small disc.
private struct BriefWords: View {
    let words: String
    /// The size of the discs with the numbers.
    let mark: CGFloat

    var body: some View {
        let size = mark
        var result = Text(verbatim: "")
        var rest = words[...]
        while let found = rest.firstMatch(of: /\[(\d{1,2})\]/) {
            let number = Int(found.1) ?? 0
            let mark = (1...50).contains(number) ? Text("\(Image(systemName: "\(number).circle.fill"))").font(.system(size: size)).foregroundStyle(Color.sourceMark) : Text(verbatim: String(found.0))
            result = Text("\(result)\(Text(simplified: String(rest[..<found.range.lowerBound])))\(mark)")
            rest = rest[found.range.upperBound...]
        }
        return Text("\(result)\(Text(simplified: String(rest)))")
    }
}

/// One article left in the middle: its name, and below it where it is from and how far it was read.
struct BegunRow: View {
    let item: ShelfItem
    let part: Double?
    let isBold: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(simplified: item.title).lettered(.title).fontWeight(isBold ? .bold : .semibold).foregroundStyle(Color.tone(.ink)).lineLimit(2)
            RowFacts([item.categoryTitle, item.source].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "，"),
                     part.map { "读到\(Int(($0 * 100).rounded()))%" } ?? "", isAway: item.away == .own)
        }
        .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
    }
}

/// All that one meeting or programme brought, in one line that leads there.
struct BatchRow: View {
    let category, name: String
    let count, updated: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(simplified: "\(name)，新增\(count.words)\(category == "会议" ? "个议题" : "期")").lettered(.title).foregroundStyle(Color.tone(.ink)).lineLimit(2).multilineTextAlignment(.leading)
            RowFacts(category, Date(timeIntervalSince1970: Double(updated)).listWords)
        }
        .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

/// Questions and things to do, over 「今天」, so that back leads here.
struct AskCover: View {
    let episodes: Episodes
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            AgentView(organizer: episodes.organizer, episodes: episodes)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
        }
    }
}
