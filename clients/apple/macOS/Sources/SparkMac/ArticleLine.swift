import SwiftUI

/// An article in a list. Every list of the window shows it in the same way.
struct ArticleLine: View {
    @Environment(ReaderPreferences.self) private var prefs
    @Environment(EpisodeSupplementMenu.self) private var episodeMenu: EpisodeSupplementMenu?
    let workspace: Workspace
    let article: Article
    /// One more action of the page that shows the article.
    var extra: (title: String, symbol: String, action: () -> Void)?
    @State private var hovered = false
    @FocusState private var focused: Bool

    static func facts(_ article: Article, date: Bool = true) -> String {
        [article.kind, article.source, date ? article.dateLabel : ""].filter { !$0.isEmpty }.joined(separator: "，")
    }

    var body: some View {
        let isRead = workspace.isRead(article)
        Button { workspace.select(article) } label: {
            VStack(alignment: .leading, spacing: 0) {
                Text(article.title).font(.system(size: 17, weight: isRead ? .regular : .semibold)).lineSpacing(5)
                    .foregroundStyle(hovered ? prefs.accent : isRead ? Theme.muted : Theme.ink)
                    .fixedSize(horizontal: false, vertical: true).frame(minHeight: 26)
                if !article.summary.isEmpty, article.summary != article.title {
                    Text(article.summary).font(.system(size: 14.5)).lineSpacing(5).lineLimit(2)
                        .foregroundStyle(Theme.muted).padding(.top, 2)
                }
                Text(Self.facts(article)).font(.system(size: 13)).foregroundStyle(Theme.muted)
                    .lineLimit(1).truncationMode(.middle)
                    .padding(.trailing, 104).padding(.top, 5)
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 14).padding(.bottom, 15)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($focused)
        .accessibilityLabel(article.title)
        .accessibilityValue((isRead ? "已读，" : "未读，") + Self.facts(article))
        .overlay(alignment: .bottomTrailing) {
            HStack(spacing: 0) {
                let starred = workspace.stars.contains(article.id), later = workspace.later.contains(article.id)
                let added = workspace.selection.contains(article.id)
                if let extra { tool(extra.title, symbol: extra.symbol, isOn: false, action: extra.action) }
                tool(starred ? "取消星标" : "加星标", symbol: starred ? "star.fill" : "star", isOn: starred) { workspace.toggleFlag(article, star: true) }
                tool(later ? "移出稍后再读" : "稍后再读", symbol: later ? "bookmark.fill" : "bookmark", isOn: later) { workspace.toggleFlag(article, star: false) }
                tool(added ? "从本次复盘移除" : "加入本次复盘", symbol: added ? "checkmark" : "plus", isOn: added) { workspace.toggleMaterial(article) }
            }.padding(.bottom, 8)
        }
        .overlay(alignment: .bottom) { Theme.rule.frame(height: 1) }
        .onHover { hovered = $0 }
        .contextMenu {
            ShelfFlags(ws: workspace, x: article)
            Button(workspace.selection.contains(article.id) ? "从本次复盘移除" : "加入本次复盘") { workspace.toggleMaterial(article) }
            if let extra { Button(extra.title, action: extra.action) }
            if let episodeMenu, !episodeMenu.actions(for: article, in: workspace).isEmpty {
                Divider()
                episodeMenu.buttons(for: article, in: workspace)
            }
        }
    }

    /// Hidden until the row is pointed at, yet always there for the keyboard and for VoiceOver.
    private func tool(_ title: String, symbol: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 14)).foregroundStyle(isOn ? prefs.accent : Theme.muted)
                .frame(width: 32, height: 32).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(title).accessibilityLabel(title + "，" + article.title)
        .opacity(hovered || focused || isOn ? 1 : 0)
    }
}

/// An article in the right column.
struct ColumnArticle: View {
    @Environment(ReaderPreferences.self) private var prefs
    let workspace: Workspace
    let article: Article
    @State private var hovered = false

    var body: some View {
        Button { workspace.select(article) } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(article.title).font(.system(size: 14.5, weight: .semibold)).lineSpacing(4).lineLimit(3)
                    .foregroundStyle(hovered ? prefs.accent : Theme.ink)
                Text(ArticleLine.facts(article, date: false)).font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                    .lineLimit(1).truncationMode(.middle)
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 8).padding(.bottom, 10).contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovered = $0 }.help(article.title)
        .contextMenu { ShelfFlags(ws: workspace, x: article) }
    }
}

/// Three articles of the right column, and others on request.
struct ColumnPicks: View {
    let workspace: Workspace

    var body: some View {
        if !workspace.picks.isEmpty {
            ColumnHeading(text: "推荐") {
                if workspace.canPickOthers { PageLink("换一批") { workspace.pick(others: true) } }
            }
            ForEach(workspace.picks) { ColumnArticle(workspace: workspace, article: $0) }
        }
    }
}
