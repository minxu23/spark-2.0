import SwiftUI

struct ArticleRow: View {
    @Environment(ReaderPreferences.self) private var prefs
    let article: Article
    var selected = false
    var compact = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 5) {
                Text("\(article.source) · \(article.kind)").font(.caption).foregroundStyle(Theme.muted)
                Text(article.title).font(.headline)
                if !compact {
                    Text(article.summary).font(.subheadline).foregroundStyle(Theme.muted).lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 9)
            .padding(.horizontal, compact ? 9 : 0)
            .background(selected ? Theme.soft : .clear, in: .rect(cornerRadius: compact ? 4 : 7))
            .overlay(alignment: .leading) {
                if selected && compact {
                    Capsule().fill(prefs.signal).frame(width: 3).padding(.vertical, 12)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
