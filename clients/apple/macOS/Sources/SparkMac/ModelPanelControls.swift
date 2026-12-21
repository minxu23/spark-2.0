import SwiftUI

struct ModelPanelModelField: View {
    let role: ModelRole
    let target: ModelConnection
    let setModel: (String) -> Void

    @FocusState private var focused: Bool
    @State private var draft = ""

    private var modelName: Binding<String> {
        Binding(
            get: { focused ? draft : target.model },
            set: { name in
                draft = name
                setModel(name)
            }
        )
    }

    var body: some View {
        HStack {
            TextField(role.title + "的模型名称", text: modelName, prompt: Text("输入模型名称"))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .focused($focused)
                .onChange(of: focused) { _, isFocused in
                    if isFocused { draft = target.model }
                }
                .onChange(of: target.provider) { _, _ in
                    draft = target.model
                }
                .accessibilityIdentifier("model.\(role.rawValue).name")

            if !target.provider.suggestedModels.isEmpty {
                Menu("推荐模型") {
                    ForEach(target.provider.suggestedModels, id: \.self) { name in
                        Button(name) {
                            draft = name
                            setModel(name)
                        }
                    }
                }
                .fixedSize()
                .tint(nil)
                .accessibilityLabel(role.title + "推荐模型")
                .accessibilityIdentifier("model.\(role.rawValue).suggestions")
            }
        }
    }
}

struct ModelPanelNote: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(Theme.muted)
            .fixedSize(horizontal: false, vertical: true)
    }
}
