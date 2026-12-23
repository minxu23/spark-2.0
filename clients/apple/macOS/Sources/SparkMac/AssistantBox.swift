import SwiftUI

struct AssistantBox: View {
    @Environment(ReaderPreferences.self) private var prefs
    @Bindable var workspace: Workspace
    let displayName: String
    var askInReview: ((String, Article) -> Void)? = nil
    @State private var submitted: String?

    private var isInspector: Bool { workspace.route.inspector == .assistant }
    private var current: Article? { isInspector ? workspace.selected : nil }
    private var question: String { workspace.discussionDraft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private let counterexample = "这个判断有哪些反例？"

    var body: some View {
        if let article = current {
            articleAssistant(article).id(article.id)
                .onChange(of: article.id) { submitted = nil }
        } else {
            reviewAssistant
        }
    }

    private func articleAssistant(_ article: Article) -> some View {
        let gridExample = !workspace.isLocal && article.id == workspace.evidence.id
        let canSubmit = gridExample || workspace.isLocal
        return VStack(alignment: .leading, spacing: 16) {
            if !workspace.selection.subtracting([article.id]).isEmpty {
                Text("已选的其他资料保留在复盘。此处只查看当前文章。")
                    .font(.caption).foregroundStyle(Theme.muted)
            }
            if gridExample && submitted == nil {
                Button(counterexample) { _ = Self.fillExample(counterexample, in: $workspace.discussionDraft) }
                    .buttonStyle(.plain)
                    .frame(maxWidth: .infinity, minHeight: 36)
                    .background(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.rule))
                    .disabled(!question.isEmpty)
            }
            if let submitted {
                Text(submitted).font(.headline).textSelection(.enabled)
                let excerpts = gridExample ? [workspace.answer].compactMap { $0 } : Self.excerpts(matching: submitted, in: article)
                ForEach(Array(excerpts.enumerated()), id: \.offset) { _, excerpt in
                    Text(verbatim: excerpt).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if excerpts.isEmpty {
                    Text("本文没有匹配的段落。可改用原文中的关键词" + (canAsk(article) ? "，或带到复盘提问。" : "。"))
                        .foregroundStyle(Theme.muted)
                } else if gridExample {
                    Button("查看依据", systemImage: "arrow.up.right") {
                        workspace.route.paragraph = 1
                    }.buttonStyle(.link)
                }
            }
            if canSubmit {
                VStack(alignment: .leading, spacing: 8) {
                    TextField(gridExample ? "问\(displayName)，或输入想研究的问题…" : "在本文中查找…", text: $workspace.discussionDraft, axis: .vertical)
                        .lineLimit(2...5).textFieldStyle(.plain)
                        .accessibilityLabel(gridExample ? "问题" : "在本文中查找")
                    HStack {
                        Text(gridExample ? "当前文章 · 示例回答" : "只查找原文段落")
                            .font(.caption).foregroundStyle(Theme.muted)
                        Spacer()
                        Button {
                            submitted = question
                            if gridExample { workspace.answerQuestion() }
                        } label: {
                            Image(systemName: gridExample ? "arrow.up" : "magnifyingglass").frame(width: 20, height: 24)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(prefs.control)
                        .foregroundStyle(question.isEmpty ? Theme.ink : Theme.onControl)
                        .disabled(question.isEmpty)
                        .accessibilityLabel(gridExample ? "查看示例回答" : "查找当前文章摘录")
                    }
                }
                .padding(12)
                .background(Theme.paper, in: .rect(cornerRadius: 13))
                .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(Theme.rule).allowsHitTesting(false) }
                if canAsk(article), let askInReview {
                    Button("带到复盘提问", systemImage: "arrow.up.forward") { askInReview(question, article) }
                        .buttonStyle(.link).foregroundStyle(prefs.accent)
                        .disabled(question.isEmpty || workspace.jobs?.review.pending == true)
                        .help("把这篇文章和问题带到复盘，由你选定的模型回答")
                        .accessibilityIdentifier("reader.assistant.review")
                }
            } else {
                Text("这篇文章没有预置示例回答。").foregroundStyle(Theme.muted)
            }
        }
    }

    static func fillExample(_ prompt: String, in draft: Binding<String>) -> Bool {
        guard draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        draft.wrappedValue = prompt
        return true
    }

    private func canAsk(_ article: Article) -> Bool {
        askInReview != nil && workspace.canAskInReview(article)
    }

    /// Words that turn up in questions rather than in what is asked about.
    private static let fillers: Set<String> = [
        "什么", "怎么", "怎样", "如何", "为何", "为什么", "哪些", "哪个", "哪里", "是否", "可以", "这个", "那个", "这些", "那些",
        "这篇", "文章", "本文", "作者", "另一", "一个", "一篇", "以及", "还有", "没有", "我们", "他们",
        "the", "and", "are", "was", "is", "of", "to", "in", "on", "it", "an", "or", "for", "what", "why", "how", "which", "does", "do", "did", "this", "that", "with", "from",
    ]

    /// Paragraphs that hold the whole input, or else those that share the most of its words.
    static func excerpts(matching query: String, in article: Article) -> [String] {
        guard !query.isEmpty else { return [] }
        let paragraphs = article.sections.filter { Article.localHeading($0) == nil }
        let exact = paragraphs.filter { $0.localizedCaseInsensitiveContains(query) }
        if !exact.isEmpty { return exact.prefix(3).map { String($0.prefix(600)) } }
        let terms = LocalTasks.terms(query).filter { !fillers.contains($0.lowercased()) }
        let scored = paragraphs.enumerated().map { index, text in
            (index: index, text: text, score: terms.count(where: { text.localizedCaseInsensitiveContains($0) }))
        }
        guard let best = scored.map(\.score).max(), best > 0 else { return [] }
        // One shared word says little when another paragraph shares several.
        return scored.filter { $0.score * 2 >= best && $0.score > 0 }
            .sorted { ($1.score, $0.index) < ($0.score, $1.index) }
            .prefix(3).map { String($0.text.prefix(600)) }
    }

    private var reviewAssistant: some View {
        let emptyDraft = question.isEmpty
        return VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 8) {
                SparkMark().fill(prefs.signal).frame(width: 18, height: 18).accessibilityHidden(true)
                Text(displayName).font(.headline)
            }
            .foregroundStyle(prefs.accent)
            Text("内置示例库")
                .font(.caption).foregroundStyle(Theme.muted)
            TextField("想一起研究什么？", text: $workspace.discussionDraft, axis: .vertical)
                .lineLimit(2...4)
                .textFieldStyle(.plain)
                .padding(10)
                .background(Theme.paper, in: .rect(cornerRadius: 7))
            Button("查看示例回答", systemImage: "arrow.up") { workspace.answerQuestion() }
                .buttonStyle(.borderedProminent)
                .tint(prefs.control)
                .foregroundStyle(emptyDraft ? Theme.ink : Theme.onControl)
                .disabled(emptyDraft)
            if let answer = workspace.answer {
                Text(answer).textSelection(.enabled)
                Button("查看依据", systemImage: "arrow.up.right") { workspace.open(workspace.evidence, paragraph: 1) }
                    .buttonStyle(.link)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Theme.sidebar, in: .rect(cornerRadius: 10))
    }
}
