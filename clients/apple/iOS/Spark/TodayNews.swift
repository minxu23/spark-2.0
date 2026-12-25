import SparkCore
import SparkMobile
import SwiftUI

/// Today's brief and the question box, on one card. In the dark there is no card, and the words stand on a wash of the accent.
struct TodayCard: View {
    let edition: Edition?
    let read: (ShelfItem.Key) -> Void
    /// Nil where this phone has no model to ask.
    let ask: (() -> Void)?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        VStack(alignment: .leading, spacing: 14) {
            if let edition {
                Button { read(edition.item.key) } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("今日简报").lettered(.meta).foregroundStyle(Color.tone(.muted))
                        Text(simplified: edition.words.isEmpty ? edition.item.title : edition.words).lettered(.readTitle).foregroundStyle(Color.tone(.ink))
                            .lineLimit(8).multilineTextAlignment(.leading)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
                }
                .buttonStyle(.plain).accessibilityHint("打开今日简报")
            }
            if let ask {
                Button(action: ask) {
                    Text("提问，或交代一件事").lettered(.status).foregroundStyle(Color.tone(.muted))
                        .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading).padding(.horizontal, 16)
                        .background(dark ? Color.tone(.ink).opacity(0.08) : Color.tone(.paper), in: RoundedRectangle(cornerRadius: 23))
                        .contentShape(.rect)
                }
                .buttonStyle(.plain).accessibilityHint("向整个资料库提问")
            }
        }
        .padding(dark ? 0 : 16)
        .background(dark ? Color.clear : Color.tone(.soft), in: RoundedRectangle(cornerRadius: 24))
        .padding(.horizontal, 21).padding(.vertical, dark ? 24 : 12)
        .listRowInsets(EdgeInsets()).listRowSeparator(.hidden)
        .listRowBackground(
            ZStack {
                Color.tone(.paper)
                // Nothing at either end, so that no edge shows under the title or above what follows.
                if dark { LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: Color.tone(.accent).opacity(0.24), location: 0.3), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom) }
            }
        )
    }
}

/// One article left in the middle: its name, and how far it was read.
struct BegunRow: View {
    let title: String
    let part: Double?
    let isBold: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(simplified: title).lettered(.title).fontWeight(isBold ? .bold : nil).foregroundStyle(Color.tone(.ink)).lineLimit(2)
            Spacer(minLength: 0)
            if let part { Text("读到 \(Int((part * 100).rounded()))%").lettered(.meta).foregroundStyle(Color.tone(.muted)).monospacedDigit().layoutPriority(1) }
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
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(simplified: "\(name)，新增 \(count.words) \(category == "会议" ? "个议题" : "期")").lettered(.title).foregroundStyle(Color.tone(.ink)).lineLimit(2).multilineTextAlignment(.leading)
                Text("\(category)，\(Gatherings.day(updated))").lettered(.meta).foregroundStyle(Color.tone(.muted))
            }
            Spacer(minLength: 0)
            Chevron()
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
    }
}

/// Questions to the whole library, over 「今天」, so that back leads here.
struct AskCover: View {
    let episodes: Episodes
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            DiscussionView(discussion: episodes.discussion(.library))
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
        }
    }
}
