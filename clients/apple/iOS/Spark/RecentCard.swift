import SparkMobile
import SwiftUI

/// A card of 「复盘」: a title with a way to add, lines, and last the way to all. One row of a page.
struct RecentCard<Rows: View>: View {
    let title: String
    /// Its name and what it does. Nil where nothing can be added.
    var add: (String, () -> Void)?
    @ViewBuilder let rows: Rows

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Text(title).lettered(.cardHead).foregroundStyle(Color.tone(.ink)).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if let (name, action) = add {
                    Button(action: action) {
                        Image(systemName: "plus").font(.system(size: 19, weight: .medium)).foregroundStyle(Color.tone(.accent)).frame(width: 44, height: 44).contentShape(.rect)
                    }
                    .accessibilityLabel(name).padding(.trailing, -12)
                }
            }
            .frame(minHeight: 46)
            rows
        }
        // Buttons in one row of a list would otherwise be pressed together.
        .buttonStyle(.plain)
        .padding(.horizontal, 16).padding(.vertical, 4)
        .background(Color.tone(.soft), in: .rect(cornerRadius: 18, style: .continuous))
        .listRowInsets(EdgeInsets(top: 12, leading: BlueTopMeasure.margin, bottom: 0, trailing: BlueTopMeasure.margin))
        .listRowSeparator(.hidden).listRowBackground(PageRowGround())
    }
}

private struct RuleAbove: View {
    var body: some View { Color.tone(.rule).frame(height: 1).accessibilityHidden(true) }
}

struct RecentRow<Words: View>: View {
    let action: () -> Void
    @ViewBuilder let words: Words

    var body: some View {
        VStack(spacing: 0) {
            RuleAbove()
            Button(action: action) {
                words.padding(.top, 11).padding(.bottom, 12).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect).accessibilityElement(children: .combine)
            }
        }
    }
}

/// Where there is nothing yet.
struct RecentNone: View {
    let words: String

    var body: some View {
        VStack(spacing: 0) {
            RuleAbove()
            Text(words).lettered(.preview).foregroundStyle(Color.tone(.muted)).padding(.top, 11).padding(.bottom, 12).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// The last line of a card: all of them, and how many.
struct AllRow: View {
    let title: String
    /// Nil before they were counted.
    let count: Int?
    let action: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            RuleAbove()
            Button(action: action) {
                HStack(spacing: 9) {
                    Text(title).lettered(.tag).fontWeight(.semibold)
                    Spacer(minLength: 0)
                    if let count { Text(count.formatted()).font(.subheadline).monospacedDigit() }
                    Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).accessibilityHidden(true)
                }
                .foregroundStyle(Color.tone(.accent)).frame(minHeight: 49).contentShape(.rect)
            }
        }
    }
}
