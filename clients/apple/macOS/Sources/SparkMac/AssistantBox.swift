import SwiftUI

struct AssistantBox: View {
    @Environment(ReaderPreferences.self) private var prefs
    @Bindable var workspace: Workspace
    let displayName: String

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 8) {
                SparkMark().fill(prefs.signal).frame(width: 18, height: 18).accessibilityHidden(true)
                Text(displayName).font(.headline)
            }
            .foregroundStyle(prefs.accent)
            Text(workspace.selected == nil ? "范围：内置示例库" : "范围：当前示例文章")
                .font(.caption).foregroundStyle(Theme.muted)
            TextField("想一起研究什么？", text: $workspace.discussionDraft, axis: .vertical)
                .lineLimit(2...4)
                .textFieldStyle(.plain)
                .padding(10)
                .background(Theme.paper, in: .rect(cornerRadius: 7))
            Button("查看示例回答", systemImage: "arrow.up") { workspace.answerQuestion() }
                .buttonStyle(.borderedProminent)
                .tint(prefs.control)
                .foregroundStyle(Theme.onControl)
                .disabled(workspace.discussionDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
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
