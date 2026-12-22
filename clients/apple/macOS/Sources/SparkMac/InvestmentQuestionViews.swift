import SparkCore
import SwiftUI

/// Questions of one topic to tick. The ones the project already has cannot be added again.
struct InvestmentQuestionList: View {
    let topic: InvestmentQuestions.Topic
    let existing: Set<String>
    @Binding var chosen: Set<String>

    static func core(_ topic: InvestmentQuestions.Topic?, without existing: Set<String> = []) -> Set<String> {
        Set(topic?.questions.filter { $0.core && !existing.contains($0.question) }.map(\.question) ?? [])
    }

    var body: some View {
        let open = topic.questions.map(\.question).filter { !existing.contains($0) }
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("已选 \(chosen.count) 个。加入后是普通待办，可以修改、删除或设期限。").font(.caption).foregroundStyle(Theme.muted)
                Spacer()
                Button(chosen.count == open.count ? "全不选" : "全选") { chosen = chosen.count == open.count ? [] : Set(open) }
                    .buttonStyle(.link).foregroundStyle(Theme.accent).disabled(open.isEmpty)
            }
            ForEach(topic.questions, id: \.question) { item in
                let added = existing.contains(item.question)
                Toggle(isOn: Binding(get: { added || chosen.contains(item.question) },
                                     set: { if $0 { chosen.insert(item.question) } else { chosen.remove(item.question) } })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.question).fixedSize(horizontal: false, vertical: true)
                        Text(added ? "已在项目里" : "需要：" + item.evidence).font(.caption).foregroundStyle(Theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }.toggleStyle(.checkbox).disabled(added)
            }
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Theme.soft, in: .rect(cornerRadius: 8))
    }
}

/// Adds questions to a project that exists.
struct InvestmentQuestionSheet: View {
    let store: InvestmentStore
    let entry: InvestmentStore.Entry
    @State private var name = ""
    @State private var chosen = Set<String>()
    @State private var error = ""
    @State private var saving = false
    @Environment(\.dismiss) private var dismiss
    @Environment(ReaderPreferences.self) private var prefs

    var body: some View {
        let existing = store.questions(entry.id)
        InvestmentFrame("从模板加入问题", width: 600, error: error) {
            InvestmentLabelled("研究类型") {
                Picker("研究类型", selection: $name) {
                    ForEach(InvestmentQuestions.topics, id: \.name) { Text($0.name).tag($0.name) }
                }.secondaryPicker().labelsHidden().fixedSize()
            }
            if let topic = InvestmentQuestions.topic(name) { InvestmentQuestionList(topic: topic, existing: existing, chosen: $chosen) }
        } actions: {
            Button("加入", action: save).keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).tint(prefs.control)
                .disabled(saving || chosen.isEmpty)
        }
        .onAppear {
            guard name.isEmpty else { return }
            let own = entry.project.info.data.text("topic")
            name = InvestmentQuestions.topic(own)?.name ?? InvestmentQuestions.topics.first?.name ?? ""
        }
        .onChange(of: name) { chosen = InvestmentQuestionList.core(InvestmentQuestions.topic(name), without: existing) }
    }

    private func save() {
        saving = true
        error = ""
        Task {
            defer { saving = false }
            do { try await store.ask(entry.id, InvestmentQuestions.topic(name), chosen); dismiss() }
            catch { self.error = InvestmentMessage.text(error, store.entry(entry.id)?.project) }
        }
    }
}

extension InvestmentStore {
    /// Every question the project has, open or closed.
    func questions(_ id: String) -> Set<String> { Set(entry(id)?.project.current("task").map { $0.text("question") } ?? []) }

    /// Adds the chosen questions as open to-dos, in the order of the template and in one write.
    func ask(_ id: String, _ topic: InvestmentQuestions.Topic?, _ chosen: Set<String>) async throws {
        guard let topic, let entry = entry(id) else { return }
        let existing = questions(id)
        let changes = topic.questions.filter { chosen.contains($0.question) && !existing.contains($0.question) }.map { item in
            InvestmentChange("task", Self.newID("t"), ["question": .text(item.question), "evidence": .text(item.evidence),
                                                       "owner": .text(entry.me), "blocking": false, "state": "open"])
        }
        if !changes.isEmpty { try await write(id, changes) }
    }
}
