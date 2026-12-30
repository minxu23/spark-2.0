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
    @State private var briefModel = ""
    @State private var key = ""
    @State private var hasKey = false
    @State private var note: (works: Bool, words: String)?
    @State private var test: Task<Void, Never>?
    @State private var removing = false
    @State private var ready = false
    @State private var rewriting = false
    /// Why the brief was not begun again.
    @State private var briefNote: String?
    @Environment(MobileSession.self) private var session: MobileSession?

    private var entry: ModelChoice { ModelChoice(provider: provider, model: model, base: base) }

    private var modelInput: Binding<String> { Binding(get: { model }, set: changeModel) }

    var body: some View {
        Form {
            Section {
                Picker("模型服务", selection: Binding(get: { provider }, set: { selected in
                    guard provider != selected else { return }
                    provider = selected
                    fill()
                })) { ForEach(ModelChoice.Provider.allCases) { Text($0.title).tag($0) } }
                if provider == .compatible {
                    TextField("接口地址，如 https://api.deepseek.com/v1", text: Binding(get: { base }, set: {
                        guard base != $0 else { return }
                        key = ""
                        base = $0
                        resetTest()
                    })).keyboardType(.URL).entersCode()
                }
                SecureField(hasKey ? "密钥已保存，要换就重新填" : "密钥", text: Binding(get: { key }, set: {
                    guard key != $0 else { return }
                    key = $0
                    resetTest()
                })).entersCode()
                if hasKey { Button("删除密钥", role: .destructive) { removing = true } }
            } footer: {
                FormWords("密钥只存在这台设备的钥匙串里，不会同步，也不会备份。费用由你在模型服务的账号支付。")
            }
            .listRowBackground(Color.tone(.soft))
            Section {
                TextField("模型名", text: modelInput).entersCode()
                if !provider.suggestions.isEmpty {
                    Chips(choices: provider.suggestions.map { (ModelChoice.short($0), $0) }, chosen: [model]) { changeModel($0) }
                }
            } header: {
                FormWords("默认模型")
            } footer: {
                FormWords("小结、整理稿、译文、回答和复盘都用这个模型，今日简报在下面另选。用到时，会把相关文章的正文或节目的文字稿发给这个模型服务；复盘和讨论还会发你的划线和笔记。Spark 不会自动换成别的。")
            }
            .listRowBackground(Color.tone(.soft))
            Section {
                Button(test == nil ? "测试一下" : "正在测试…", action: check).disabled(test != nil)
                if let words = note?.words ?? assistant.problem {
                    Text(simplified: words).foregroundStyle(Color.tone(note?.works == true ? .ink : .warm)).textSelection(.enabled)
                }
            } footer: {
                FormWords("候选模型可能有地区限制。保存前即可测试，只发送一句短消息，不含你的资料。")
            }
            .listRowBackground(Color.tone(.soft))
            Section {
                Toggle("自动整理新节目", isOn: Binding(get: { assistant.isAutomatic }, set: { assistant.isAutomatic = $0 })).toggleStyle(.palette)
                    .disabled(assistant.choice == nil)
            } footer: {
                FormWords("关闭时，点「整理」才会调用模型。打开后，订阅收到有字幕或文字稿的新节目就会整理，每一期都会产生费用。不会下载音频。")
            }
            .listRowBackground(Color.tone(.soft))
            Section {
                Toggle("每天写今日简报", isOn: Binding(get: { assistant.writesBriefs }, set: { assistant.writesBriefs = $0 })).toggleStyle(.palette)
                if assistant.writesBriefs {
                    TextField("写简报的模型名", text: $briefModel).entersCode()
                    if !provider.briefSuggestions.isEmpty {
                        Chips(choices: provider.briefSuggestions.map { (ModelChoice.short($0), $0) }, chosen: [briefModel]) { briefModel = $0 }
                    }
                    if let session, let episodes = session.episodes {
                        let isWriting = rewriting || episodes.briefStatus == .writing
                        Button(isWriting ? "正在写今日简报…" : "重写今天的简报") {
                            rewriting = true
                            Task {
                                briefNote = await session.rewriteBrief()
                                rewriting = false
                            }
                        }
                        .disabled(isWriting || !episodes.canRewriteBrief)
                        if let words = briefNote ?? Self.problem(episodes.briefStatus) { Text(simplified: words).foregroundStyle(Color.tone(.warm)) }
                    }
                }
            } header: {
                FormWords("今日简报")
            } footer: {
                FormWords("每天早上5点以后第一次打开 Spark 时写一份，一天最多一份，没有新内容就不写。重写会再调用一次模型，原来那份留在资料库里。用上面的服务和密钥，模型另选，改了模型要点「保存」。会把最近新增内容的标题和摘要、随手记、最近的划线和批注，以及研究项目的名称发给这个模型，别人分享的不发。")
            }
            .listRowBackground(Color.tone(.soft))
        }
        .formPage(appearance.palette)
        .sparkDetailColumn(.form)
        .smallTitle("助手与模型")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("保存", action: save).disabled(isSame) }
        }
        .onAppear {
            guard !ready else { return }
            ready = true
            provider = assistant.choice?.provider ?? .openRouter
            fill()
        }
        .onDisappear { resetTest() }
        .confirmationDialog("删除 \(provider.title) 的密钥？", isPresented: $removing, titleVisibility: .visible) {
            Button("删除", role: .destructive) { assistant.removeKey(provider); fill() }
        } message: { Text("以后要用这个服务，需要重新填写。") }
    }

    /// The names of OpenRouter carry their maker.
    private static func problem(_ status: Episodes.BriefStatus?) -> String? {
        switch status {
        case .waiting(let why): "稍后再写，" + why
        case .failed(let why): "没写成，" + why
        case .writing, .needsModel, nil: nil
        }
    }

    private var isSame: Bool { key.isEmpty && assistant.choice == entry && assistant.briefModel(provider) == briefModel.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func fill() {
        resetTest()
        let known = assistant.entered(provider)
        (model, base, key, hasKey) = (known.model, known.base, "", assistant.hasKey(provider))
        briefModel = assistant.briefModel(provider)
    }

    private func changeModel(_ name: String) {
        guard model != name else { return }
        model = name
        resetTest()
    }

    private func resetTest() {
        test?.cancel()
        test = nil
        note = nil
    }

    private func check() {
        resetTest()
        let target = entry, token = key
        test = Task {
            guard !Task.isCancelled else { return }
            let answer = await assistant.test(target, key: token)
            guard !Task.isCancelled else { return }
            (note, test) = (answer, nil)
        }
    }

    private func save() {
        resetTest()
        if let problem = assistant.save(entry, key: key) { return note = (false, problem) }
        guard assistant.setBriefModel(briefModel, for: provider) else { return note = (false, assistant.problem ?? "设置没有存下。") }
        fill()
        note = (true, "已保存。")
        saved()
    }
}

private extension View {
    func entersCode() -> some View { textInputAutocapitalization(.never).autocorrectionDisabled() }
}
