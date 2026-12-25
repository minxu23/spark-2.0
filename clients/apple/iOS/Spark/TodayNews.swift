import SparkCore
import SparkMobile
import SwiftUI

/// What stands on the blue of 「今天」 under the title: the line of the day, today's brief and, at the lower edge, the question box.
struct TodayTopContent<Status: View>: View {
    @ViewBuilder let status: Status
    let edition: Edition?
    /// Nothing is here yet at all.
    let isBlank: Bool
    let read: (ShelfItem.Key) -> Void
    /// Nil where this phone has no model to ask.
    let ask: (() -> Void)?
    /// While several rows are chosen nothing here opens.
    var isPicking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            status
            Group {
                if isBlank {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("还没有资料").lettered(.section)
                        Text("点＋添加订阅、链接或随手记，也可以在别的 App 里点「分享」收录。").lettered(.status).foregroundStyle(Color.onBlueFaint)
                    }
                } else if let edition {
                    Button { read(edition.item.key) } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("今日简报").lettered(.meta).foregroundStyle(Color.onBlueFaint)
                            // As many lines as there is room for.
                            Text(simplified: edition.words.isEmpty ? edition.item.title : edition.words).lettered(.readTitle).multilineTextAlignment(.leading)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).contentShape(.rect)
                    }
                    .buttonStyle(.plain).accessibilityHint("打开今日简报")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .disabled(isPicking)
            if let ask {
                Button(action: ask) {
                    Text("提问，或交代一件事").lettered(.status).foregroundStyle(Color.tone(.muted)).lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading).padding(.horizontal, 16)
                        .background(Color.blueField, in: .rect(cornerRadius: 23)).contentShape(.rect)
                }
                .buttonStyle(.plain).accessibilityHint("向整个资料库提问")
                .layoutPriority(1).disabled(isPicking)
            }
        }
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
