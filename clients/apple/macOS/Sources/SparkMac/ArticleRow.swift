import SwiftUI

struct ArticleRow: View {
    @Environment(ReaderPreferences.self) private var prefs
    let article: Article
    var selected = false
    var compact = false
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(article.kind).font(.caption.weight(.medium)).fixedSize()
                    if !article.source.isEmpty {
                        Text(article.source).font(.caption).lineLimit(1).truncationMode(.middle)
                    }
                }.foregroundStyle(Theme.muted)
                Text(article.title).font(.headline)
                    .foregroundStyle(hovered ? prefs.accent : Theme.ink)
                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                if !compact && !article.summary.isEmpty && article.summary != article.title {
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
        .onHover { hovered = $0 }
        .help(article.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

extension Workspace {
    func shelfContinuation(excluding leadID: String? = nil) -> Article? {
        guard let local else { return continuation }
        if let article = continuation, article.id != leadID,
           article.kind != "简报" || !hasReadBrief(article) { return article }

        // 正在今天页显示的简报或已读后重开的简报可能占据最近阅读首项。
        // 沿用原有顺序寻找下一篇可续读资料。
        for id in recentlyRead where id != leadID {
            guard jobs?.organization.entries[id]?.folded != true,
                  progress[id] != 0, (progress[id] ?? 1) < 100,
                  let article = local.articles.first(where: { $0.id == id }),
                  article.kind != "简报" || !hasReadBrief(article) else { continue }
            return article
        }
        return nil
    }
}

struct ShelfContinuation: View {
    let workspace: Workspace
    let article: Article
    var featured = false
    var compact = false

    var body: some View {
        if workspace.continuation?.id == article.id {
            ContinueReading(workspace: workspace, featured: featured, compact: compact)
        } else {
            VStack(alignment: .leading, spacing: 5) {
                Text("继续阅读").font(.system(size: compact ? 13 : 16, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                ArticleRow(article: article, compact: compact) { workspace.open(article) }
            }
        }
    }
}
