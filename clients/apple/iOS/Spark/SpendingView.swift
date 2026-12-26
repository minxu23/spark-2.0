import SparkMobile
import SwiftUI

/// 「联网与花费」, a page of 「我的」: the one switch and the daily limit of what Spark asks without a tap.
struct SpendingPage: View {
    @Environment(MobileSession.self) private var session
    @State private var typed = ""
    @State private var isWrong = false
    @FocusState private var typing: Bool

    var body: some View {
        let spending = session.spending
        Form {
            Section {
                Toggle("允许联网和后台花费", isOn: Binding(get: { spending.isOn }, set: { on in
                    // A limit that is still being typed counts before anything is begun.
                    if on {
                        keep()
                        // The keyboard stays, so that the words about the limit stay too.
                        if isWrong { return }
                        typing = false
                    }
                    session.setSpending(on: on)
                })).toggleStyle(.palette)
                HStack {
                    Text("每日上限（美元）")
                    Spacer()
                    TextField("1", text: $typed).keyboardType(.decimalPad).multilineTextAlignment(.trailing).focused($typing).frame(maxWidth: 100)
                        .accessibilityLabel("每日上限（美元）")
                }
            } footer: {
                Text(simplified: isWrong ? "上限填0.1到100之间的数。" : "「最近关注」「机构观点」和交给智能体的后台任务共用。它们会用你的模型密钥、联网搜索，到上限当天就停，第二天恢复。你点按钮让它做的事不算在里面。")
            }
            if spending.isOn {
                Section {
                    Text(simplified: spending.words())
                } footer: {
                    Text(simplified: "标“估算”的是按模型标价和用量算的，以模型服务的账单为准。" + (spending.isAssumed() ? "有的模型查不到单价，按每百万token输入10美元、输出50美元算，多半高于实际。" : "查不到单价的模型按每百万token输入10美元、输出50美元算。"))
                }
            }
        }
        .smallTitle("联网与花费")
        .toolbar {
            if typing { ToolbarItem(placement: .keyboard) { Button("完成") { typing = false } } }
        }
        .onAppear {
            session.openFocus()
            typed = plain(spending.limit)
        }
        .onChange(of: typing) { if !typing { keep() } }
        .onDisappear(perform: keep)
    }

    private func plain(_ amount: Double) -> String { amount == amount.rounded() ? String(Int(amount)) : String(amount) }

    private func keep() {
        guard !typed.isEmpty else {
            isWrong = false
            return
        }
        let amount = Double(typed.replacing(",", with: "."))
        isWrong = !(amount.map { session.spending.set(limit: $0) } ?? false)
        if isWrong { typed = plain(session.spending.limit) }
    }
}

struct SpendingSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            SpendingPage().toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
    }
}
