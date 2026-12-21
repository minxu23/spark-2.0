import SwiftUI

struct AssistantBox: View {
    @Environment(ReaderPreferences.self) private var prefs
    @Bindable var workspace: Workspace
    let displayName: String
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
                let excerpt = gridExample ? workspace.answer : Self.excerpt(matching: submitted, in: article)
                if let excerpt {
                    Text(excerpt).textSelection(.enabled)
                    if gridExample {
                        Button("查看依据", systemImage: "arrow.up.right") {
                            workspace.route.paragraph = 1
                        }.buttonStyle(.link)
                    }
                } else {
                    Text("当前文章没有匹配的摘录。可改用原文中的关键词。")
                        .foregroundStyle(Theme.muted)
                }
            }
            if canSubmit {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("问\(displayName)，或输入想研究的问题…", text: $workspace.discussionDraft, axis: .vertical)
                        .lineLimit(2...5).textFieldStyle(.plain)
                        .accessibilityLabel("问题")
                    HStack {
                        Text(gridExample ? "当前文章 · 示例回答" : "当前文章 · 本机摘录")
                            .font(.caption).foregroundStyle(Theme.muted)
                        Spacer()
                        Button {
                            submitted = question
                            if gridExample { workspace.answerQuestion() }
                        } label: {
                            Image(systemName: "arrow.up").frame(width: 20, height: 24)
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

    static func excerpt(matching query: String, in article: Article) -> String? {
        guard !query.isEmpty else { return nil }
        return article.sections.first {
            Article.localHeading($0) == nil && $0.localizedCaseInsensitiveContains(query)
        }.map { String($0.prefix(600)) }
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
