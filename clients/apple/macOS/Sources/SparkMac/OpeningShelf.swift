import SwiftUI

struct OpeningShelf: View {
    // The caller supplies recent articles in display order and owns the handoff to the reader.
    let articles: [Article]
    @Binding var selection: String?
    @Binding var paragraph: Int?
    let cancel: () -> Void

    @Environment(ReaderPreferences.self) private var preferences: ReaderPreferences?

    private var selectedArticle: Article? {
        guard let selection else { return nil }
        return articles.first { $0.id == selection }
    }

    var body: some View {
        if articles.isEmpty {
            HStack(spacing: 9) {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityHidden(true)
                Text("正在打开资料库…")
                    .font(.callout)
                    .foregroundStyle(Theme.muted)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .bottom) { Button("取消打开", action: cancel).padding(24) }
            .onExitCommand(perform: cancel)
        } else {
            let article = selectedArticle
            VStack(spacing: 0) {
                toolbar(reading: article != nil)
                Rectangle()
                    .fill(Theme.rule)
                    .frame(height: 1)
                    .accessibilityHidden(true)
                if let article {
                    preview(article)
                        .id(article.id)
                } else {
                    recent
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.paper)
            .foregroundStyle(Theme.ink)
            .onExitCommand(perform: cancel)
        }
    }

    private func toolbar(reading: Bool) -> some View {
        HStack(spacing: 16) {
            if reading {
                Button {
                    selection = nil
                } label: {
                    Label("返回最近资料", systemImage: "chevron.left")
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.accent)
            } else {
                Label("最近资料", systemImage: "books.vertical")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
            }

            Spacer()

            Button("取消打开", action: cancel)
                .buttonStyle(.plain)
                .foregroundStyle(Theme.muted)
        }
        .font(.callout)
        .padding(.vertical, 15)
        .frame(maxWidth: 720)
        .padding(.horizontal, 28)
        .frame(maxWidth: .infinity)
    }

    private var recent: some View {
        ScrollView {
            LazyVStack(spacing: 2) {
                ForEach(articles) { article in
                    Button {
                        selection = article.id
                    } label: {
                        HStack(spacing: 16) {
                            VStack(alignment: .leading, spacing: 5) {
                                metadata(article)
                                Text(article.title)
                                    .font(.headline)
                                    .foregroundStyle(Theme.ink)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                            }

                            Spacer(minLength: 8)

                            if let modified = article.modified {
                                Text(modified, format: .dateTime.month().day())
                                    .font(.caption)
                                    .foregroundStyle(Theme.muted)
                                    .fixedSize()
                            }

                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Theme.accent)
                                .accessibilityHidden(true)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(OpeningShelfRowStyle())
                }
            }
            .padding(.vertical, 18)
            .frame(maxWidth: 720)
            .padding(.horizontal, 28)
            .frame(maxWidth: .infinity)
        }
    }

    private func preview(_ article: Article) -> some View {
        let layout = preferences?.layout ?? ReaderPreferences.Layout()
        let bodyFont: Font = layout.body == "system" ? .system(size: layout.size) : .custom(layout.body, size: layout.size)

        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                metadata(article)
                Text(article.title)
                    .font(.system(size: 28, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)

                if article.sections.isEmpty {
                    Text("暂无正文")
                        .font(.callout)
                        .foregroundStyle(Theme.muted)
                } else {
                    ForEach(article.sections.indices, id: \.self) { index in
                        let section = article.sections[index]
                        if let heading = Article.localHeading(section) {
                            Text(heading.title)
                                .font(.system(size: heading.level <= 2 ? 21 : 18, weight: .semibold))
                                .accessibilityAddTraits(.isHeader)
                        } else {
                            Text(section)
                                .font(bodyFont)
                                .lineSpacing(6)
                        }
                    }
                }
            }
            .scrollTargetLayout()
            .textSelection(.enabled)
            .frame(maxWidth: 640, alignment: .leading)
            .padding(.horizontal, 28)
            .padding(.top, 34)
            .padding(.bottom, 48)
            .frame(maxWidth: .infinity)
        }
        .scrollPosition(id: $paragraph, anchor: .top)
    }

    private func metadata(_ article: Article) -> some View {
        HStack(spacing: 8) {
            Text(article.kindWord)
                .fontWeight(.medium)
                .foregroundStyle(Theme.accent)
                .fixedSize()
            if !article.sourceWord.isEmpty {
                Text(article.sourceWord)
                    .foregroundStyle(Theme.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .font(.caption)
    }
}

private struct OpeningShelfRowStyle: ButtonStyle {
    @State private var hovered = false
    @Environment(\.isFocused) private var focused

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                configuration.isPressed || focused ? Theme.selection : hovered ? Theme.hover : Color.clear,
                in: RoundedRectangle(cornerRadius: 8)
            )
            .onHover { hovered = $0 }
    }
}
