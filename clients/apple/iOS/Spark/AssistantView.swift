import SparkMobile
import SwiftUI

/// Which model writes the summaries. The key goes into the keychain and is not shown again.
struct AssistantView: View {
    let assistant: Assistant
    /// After a choice was saved, when this page was opened for one.
    var saved: () -> Void = {}
    @State private var provider = ModelChoice.Provider.openRouter
    @State private var model = ""
    @State private var base = ""
    @State private var key = ""
    @State private var hasKey = false
    @State private var note: (works: Bool, words: String)?
    @State private var test: Task<Void, Never>?
    @State private var removing = false
    @State private var ready = false

    private var entry: ModelChoice { ModelChoice(provider: provider, model: model, base: base) }

    var body: some View {
        Form {
            Section {
                Picker("模型服务", selection: $provider) { ForEach(ModelChoice.Provider.allCases) { Text($0.title).tag($0) } }
                if provider == .compatible {
                    TextField("接口地址，如 https://api.deepseek.com/v1", text: $base, axis: .vertical).keyboardType(.URL).entersCode()
                }
                SecureField(hasKey ? "密钥已保存，要换就重新填" : "密钥", text: $key).entersCode()
                if hasKey { Button("删除密钥", role: .destructive) { removing = true } }
            } footer: {
                FormWords("密钥只存在这台设备的钥匙串里，不会同步，也不会备份。费用由你在模型服务的账号支付。")
            }
            .listRowBackground(Color.tone(.soft))
            Section {
                TextField("模型名", text: $model, axis: .vertical).entersCode()
                if !provider.suggestions.isEmpty {
                    Chips(choices: provider.suggestions.map { (Self.short($0), $0) }, chosen: [model]) { model = $0 }
                }
            } header: {
                FormWords("默认模型")
            } footer: {
                FormWords("小结、整理稿、译文、回答和复盘都用这个模型。用到时，会把相关文章的正文或节目的文字稿发给这个模型服务；复盘和讨论还会发你的划线和笔记。Spark 不会自动换成别的。")
            }
            .listRowBackground(Color.tone(.soft))
            Section {
                Button(test == nil ? "测试一下" : "正在测试…", action: check).disabled(test != nil)
                if let words = note?.words ?? assistant.problem {
                    Text(simplified: words).foregroundStyle(Color.tone(note?.works == true ? .ink : .warm)).textSelection(.enabled)
                }
            } footer: {
                FormWords("测试会发一句很短的话，不含你的资料。")
            }
            .listRowBackground(Color.tone(.soft))
            Section {
                Toggle("自动整理新节目", isOn: Binding(get: { assistant.isAutomatic }, set: { assistant.isAutomatic = $0 })).tint(Color.tone(.control))
                    .disabled(assistant.choice == nil)
            } footer: {
                FormWords("关闭时，点「整理」才会调用模型。打开后，订阅收到有字幕或文字稿的新节目就会整理，每一期都会产生费用。不会下载音频。")
            }
            .listRowBackground(Color.tone(.soft))
        }
        .scrollContentBackground(.hidden).background(Color.tone(.paper))
        .navigationTitle("助手与模型").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("保存", action: save).disabled(isSame) }
        }
        .onAppear {
            guard !ready else { return }
            ready = true
            provider = assistant.choice?.provider ?? .openRouter
            fill()
        }
        .onChange(of: provider) { fill() }
        .onChange(of: entry) { note = nil }
        .onDisappear { test?.cancel() }
        .confirmationDialog("删除 \(provider.title) 的密钥？", isPresented: $removing, titleVisibility: .visible) {
            Button("删除", role: .destructive) { assistant.removeKey(provider); fill() }
        } message: { Text("以后要用这个服务，需要重新填写。") }
    }

    /// The names of OpenRouter carry their maker.
    private static func short(_ name: String) -> String { name.split(separator: "/").last.map(String.init) ?? name }

    private var isSame: Bool { key.isEmpty && assistant.choice == entry }

    private func fill() {
        let known = assistant.entered(provider)
        (model, base, key, note, hasKey) = (known.model, known.base, "", nil, assistant.hasKey(provider))
        test?.cancel()
        test = nil
    }

    private func check() {
        note = nil
        test = Task {
            let answer = await assistant.test(entry, key: key)
            guard !Task.isCancelled else { return }
            (note, test) = (answer, nil)
        }
    }

    private func save() {
        if let problem = assistant.save(entry, key: key) { return note = (false, problem) }
        fill()
        note = (true, "已保存。")
        saved()
    }
}

private extension View {
    func entersCode() -> some View { textInputAutocapitalization(.never).autocorrectionDisabled() }
}
