import enum SparkMobile.ForeignJSON
import class SparkCore.ResearchPipeline
import SwiftUI

enum ModelService: String, Codable, CaseIterable, Sendable {
  case local = "Ollama"
  case router = "OpenRouter"
  case claude = "Anthropic"

  case compatible = "OpenAI 兼容"
  func request(model: String, prompt: String, token: String, maxTokens:Int = 2500, base:String = "", limit:Int = 30000, timeout:TimeInterval = 90, jsonSchema: String? = nil) throws -> URLRequest {
    let url: String
    switch self {
    case .local: throw URLError(.badURL)
    case .compatible: url = try CompatibleEndpoint.validate(base) + "/chat/completions"
    case .router: url = "https://openrouter.ai/api/v1/chat/completions"
    case .claude: url = "https://api.anthropic.com/v1/messages"
    }
    guard self != .local, let endpoint = URL(string: url) else { throw URLError(.badURL) }
    var req = URLRequest(url: endpoint, timeoutInterval: timeout)
    req.httpMethod = "POST"
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.setValue("Spark/1.0", forHTTPHeaderField: "User-Agent")
    if self != .claude {
      req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
    } else {
      req.setValue(token, forHTTPHeaderField: "x-api-key")
      req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
    }
    var body: [String: Any] = [
      "model": model, "max_tokens": maxTokens,
      "messages": [["role": "user", "content": String(prompt.prefix(limit))]],
    ]
    if let jsonSchema, self == .router || self == .compatible,
       let schema = try? JSONSerialization.jsonObject(with: Data(jsonSchema.utf8)) {
      body["response_format"] = [
        "type": "json_schema",
        "json_schema": ["name": "spark_brain", "strict": true, "schema": schema]
      ]
    }
    req.httpBody = try JSONSerialization.data(withJSONObject: body)
    return req
  }
  func parse(_ data: Data, requireComplete: Bool = false) throws -> String {
    let dict = try ForeignJSON.object(data) as? [String: Any]
    let choices = dict?["choices"] as? [[String: Any]]
    if requireComplete {
      let reason = (dict?["stop_reason"] as? String) ?? (choices?.first?["finish_reason"] as? String)
      if reason == "length" || reason == "max_tokens" { throw ResearchPipeline.OutputTruncated() }
      if let reason, !["stop", "end_turn", "stop_sequence"].contains(reason) {
        throw LibraryWriter.Failure("模型未正常完成输出，已停止研究。")
      }
    }
    let message = choices?.first?["message"] as? [String: Any]
    let blocks = dict?["content"] as? [[String: Any]]
    let result =
      self != .claude
      ? message?["content"] as? String
      : blocks?.compactMap { $0["text"] as? String }.joined(separator: "\n")
    guard let result, !result.isEmpty else { throw LibraryWriter.Failure("服务没有返回正文。") }
    return result
  }
  func ask(_ question: String, context: String, model: String) async throws -> String {
    try await ModelConnection(provider:self, model:model).ask(question, context:context)
  }
}

#if SPARK_KEYCHAIN_DIAGNOSTICS
import Security
struct ModelCredentials {
  let service: String
  let account: String
  let storage: SecKeychain?

  init(_ provider:ModelService, service:String = "local.spark2.review", storage:SecKeychain? = nil) {
    self.service = service
    self.account = provider.rawValue
    self.storage = storage
  }
  private var query: [String: Any] {
    var attributes: [String:Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service, kSecAttrAccount as String: account,
    ]
    if let storage { attributes[kSecMatchSearchList as String] = [storage] }
    return attributes
  }
  func save(_ secret: String) throws {
    let clean = secret.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !clean.isEmpty else { throw LibraryWriter.Failure("请填写密钥。") }
    let attributes = [kSecValueData as String: Data(clean.utf8)]
    var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    if status == errSecItemNotFound {
      var item = query
      if let storage {
        item.removeValue(forKey:kSecMatchSearchList as String)
        item[kSecUseKeychain as String] = storage
      }
      item[kSecValueData as String] = Data(clean.utf8)
      item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
      status = SecItemAdd(item as CFDictionary, nil)
    }
    guard status == errSecSuccess else { throw LibraryWriter.Failure("无法保存到本机钥匙串。") }
  }
  func remove() throws {
    let result = SecItemDelete(query as CFDictionary)
    guard result == errSecSuccess || result == errSecItemNotFound else {
      throw LibraryWriter.Failure("无法移除钥匙串中的密钥。")
    }
  }
  func secret() throws -> String {
    var q = query
    q[kSecReturnData as String] = true
    var item: CFTypeRef?
    guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data,
      let value = String(data: data, encoding: .utf8)
    else {
      throw LibraryWriter.Failure("请在「我的」中为所选服务设置密钥。")
    }
    return value
  }
}

#endif

private struct KeyEntry: View {
    let service: ModelService
    let store: ModelKeyStore
    let invalidateTests: () -> Void
    @Binding var secret: String
    @AppStorage private var source: ModelKeySource
    @State private var status = ""
    @State private var automaticStatus = ""
    @State private var confirmReplacement = false
    @State private var confirmingRemoval = false

    init(service: ModelService, store: ModelKeyStore, secret: Binding<String>, invalidateTests: @escaping () -> Void) {
        self.service = service
        self.store = store
        self.invalidateTests = invalidateTests
        _secret = secret
        _source = AppStorage(wrappedValue: .automatic, store.preferenceKey)
    }

    var body: some View {
        if store.selectedSource == nil {
            detail("密钥来源设置失效，调用已暂停。请重新选择。")
            Button("恢复自动选择") {
                source = .automatic
                refreshAutomaticSource()
                invalidateTests()
            }
        }
        Picker("密钥来源", selection: $source) {
            Text("自动").tag(ModelKeySource.automatic)
            Text("密钥文件").tag(ModelKeySource.file)
            Text("环境变量").tag(ModelKeySource.environment)
            if source == .keychain { Text("钥匙串（已停用）").tag(ModelKeySource.keychain).disabled(true) }
        }
        .secondaryPicker()
        .onChange(of: source, initial: true) { oldSource, newSource in
            if oldSource != newSource {
                secret = ""
                status = ""
                confirmReplacement = false
                invalidateTests()
            }
            if newSource == .automatic && store.selectedSource != nil { refreshAutomaticSource() }
        }

        switch source {
        case .automatic:
            HStack {
                detail(automaticStatus)
                Spacer()
                Button("刷新来源") {
                    refreshAutomaticSource()
                    invalidateTests()
                }
                .help("按密钥文件、环境变量的顺序检查来源。")
            }
        case .file:
            detail("密钥以明文保存在 \(store.fileLabel)。" + (service == .compatible ? "仅供当前接口使用。" : "与 Spark 1.0 共用。"))
        case .environment:
            detail("读取环境变量 \(store.environmentName)。此处只读。")
        case .keychain:
            detail("钥匙串已停用，请手动选择密钥文件或环境变量。")
        }

        if source == .file {
            HStack {
                SecureField(service.rawValue + " 密钥", text: $secret, prompt: Text("输入或更新密钥"))
                    .disabled(confirmReplacement)
                    .onChange(of: secret) { _, value in
                        if value.isEmpty { confirmReplacement = false } else { status = "" }
                    }
                Button("保存密钥") { save(replace: false) }
                    .disabled(confirmReplacement || secret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if source == .file && confirmReplacement {
                detail("密钥文件已存在，覆盖将替换现有密钥。")
                HStack {
                    Button("取消") { confirmReplacement = false }
                    Button("确认覆盖密钥文件", role: .destructive) { save(replace: true) }
                }
            }
            Button("移到废纸篓", role:.destructive) {
                confirmingRemoval = true
            }
            .disabled(confirmReplacement || !secret.isEmpty)
            .confirmationDialog("移除 " + service.rawValue + " 的密钥？", isPresented:$confirmingRemoval) {
                Button("确认移除", role:.destructive) {
                    do {
                        try store.remove(from:source)
                        status = "已移除，当前来源将不可用。"
                        invalidateTests()
                    } catch { status = "未能移除，请核对权限和密钥来源。" }
                }
                Button("取消", role:.cancel) {}
            } message: {
                Text("文件将移到废纸篓。使用该文件的 Spark 1.0 也会受影响。")
            }
            if !status.isEmpty { detail(status) }
        }
    }

    private func detail(_ message: String) -> some View {
        Text(message).font(.caption).foregroundStyle(Theme.muted)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func refreshAutomaticSource() {
        do {
            switch try store.activeSource(.automatic) {
            case .file:
                automaticStatus = "当前来源为密钥文件。"
            case .environment:
                automaticStatus = "当前来源为环境变量 \(store.environmentName)。"
            case .keychain:
                automaticStatus = "钥匙串已停用。"
            case .automatic:
                automaticStatus = "无法确认当前密钥来源。"
            }
        } catch let error as LibraryWriter.Failure {
            automaticStatus = error.localizedDescription
        } catch {
            automaticStatus = "无法确认当前密钥来源，请检查密钥文件和环境变量。"
        }
    }

    private func save(replace: Bool) {
        guard source == .file else { return }
        guard !replace || (source == .file && confirmReplacement) else { return }
        guard !secret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        confirmReplacement = false
        status = ""
        do {
            try store.save(secret, to: source, replace: replace)
            secret = ""
            status = "已保存到密钥文件。"
            invalidateTests()
        } catch is ModelKeyStore.ExistingFile where source == .file && !replace {
            confirmReplacement = true
        } catch let error as LibraryWriter.Failure where source == .file {
            status = error.localizedDescription
        } catch {
            status = "无法保存密钥文件，请检查文件和目录的权限。"
        }
    }
}

struct ModelPanel: View {
    let jobs: LibraryJobs
    private let usageStore: ModelUsage.Store
    private let keyStore: (ModelService) -> ModelKeyStore
    @State private var rateRevision = 0

    @AppStorage("model.compatible.base") private var compatibleBase = ""
    @State private var editingService: ModelService
    @State private var secret = ""
    @State private var keyRevisions: [ModelService: Int] = [:]
    @State private var endpointDraft = ""
    @State private var endpointStatus = ""
    @State private var endpointRejected = false
    @State private var reviewExpanded: Bool
    @State private var processingExpanded: Bool

    init(jobs: LibraryJobs, advancedExpanded: Bool = false, usageStore: ModelUsage.Store = ModelUsage.store,
         keyStore: @escaping (ModelService) -> ModelKeyStore = { ModelKeyStore($0) }) {
        self.keyStore = keyStore
        self.jobs = jobs
        self.usageStore = usageStore
        _editingService = State(initialValue: jobs.target(.answer).provider)
        _reviewExpanded = State(initialValue: advancedExpanded)
        _processingExpanded = State(initialValue: advancedExpanded)
    }

    private var controlsLocked: Bool { jobs.busy || jobs.translation.running }

    private var hasSavedEndpoint: Bool {
        !compatibleBase.isEmpty && (try? CompatibleEndpoint.validate(compatibleBase)) != nil
    }

    var body: some View {
        Section("模型服务与密钥") {
            Picker("正在编辑的服务", selection: Binding(
                get: { editingService },
                set: { service in
                    if service != editingService { secret = "" }
                    editingService = service
                }
            )) {
                ForEach(ModelService.allCases, id: \.self) { service in
                    Text(service.rawValue).tag(service)
                }
            }
            .secondaryPicker()
            .accessibilityIdentifier("model.credentials.provider")

            if editingService == .local {
                ModelPanelNote("Ollama 在本机运行，无需密钥。")
            } else if editingService == .compatible {
                endpointEditor
                if hasSavedEndpoint && endpointDraft == compatibleBase {
                    keyEntry(.compatible)
                }
            } else {
                keyEntry(editingService)
            }
            ModelPanelNote("使用同一服务的任务共用密钥。在下方为各任务选择服务和模型。")
        }
        .disabled(controlsLocked)
        .onChange(of: compatibleBase, initial: true) { oldBase, newBase in
            if oldBase == newBase || endpointDraft == oldBase {
                endpointDraft = newBase
            }
            if oldBase != newBase {
                if editingService == .compatible { secret = "" }
                keyRevisions[.compatible, default: 0] += 1
            }
        }

        Section("复盘服务") {
            role(.answer)
            DisclosureGroup("高级设置", isExpanded: $reviewExpanded) {
                role(.planner)
                role(.report)
            }
            .accessibilityIdentifier("model.review.advanced")
        }
        .disabled(controlsLocked)

        Section("内容处理") {
            role(.summary)
            role(.episode)
            DisclosureGroup("高级设置", isExpanded: $processingExpanded) {
                role(.quality)
                role(.translation)
            }
            .accessibilityIdentifier("model.processing.advanced")
        }
        .disabled(controlsLocked)

        Section("用量与费用") {
            UsagePanel(ledger:usageStore) { rateRevision += 1 }
        }
    }

    private var endpointEditor: some View {
        Group {
            LabeledContent("HTTPS 接口地址") {
                HStack {
                    TextField("HTTPS 接口地址", text: Binding(
                        get: { endpointDraft },
                        set: { text in
                            endpointDraft = text
                            endpointStatus = ""
                            if text != compatibleBase { secret = "" }
                        }
                    ),
                              prompt: Text("https://api.example.com/v1"))
                        .labelsHidden()
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("model.compatible.base")
                        .onChange(of: endpointDraft) { _, value in
                            if value != compatibleBase {
                                secret = ""
                                keyRevisions[.compatible, default: 0] += 1
                            }
                        }
                    Button("保存地址", action: saveEndpoint)
                        .disabled(endpointDraft == compatibleBase ||
                                  endpointDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("model.compatible.save")
                }
            }
            ModelPanelNote("请先保存接口地址，再设置密钥。更换地址需要为新接口设置独立密钥。")
            if !endpointStatus.isEmpty {
                Text(endpointStatus)
                    .font(.caption)
                    .foregroundStyle(endpointRejected ? Color.red : Theme.muted)
            }
        }
    }

    private func saveEndpoint() {
        do {
            let validated = try CompatibleEndpoint.validate(endpointDraft)
            if validated != compatibleBase { secret = "" }
            compatibleBase = validated
            endpointDraft = validated
            endpointRejected = false
            endpointStatus = "已保存接口地址。"
        } catch let error as LibraryWriter.Failure {
            endpointRejected = true
            endpointStatus = error.localizedDescription
        } catch {
            endpointRejected = true
            endpointStatus = "接口地址无效，请检查 HTTPS 地址。"
        }
    }

    private func keyEntry(_ service: ModelService) -> some View {
        KeyEntry(service: service, store:keyStore(service), secret: $secret) {
            keyRevisions[service, default: 0] += 1
        }
        .id(service.rawValue + (service == .compatible ? compatibleBase : ""))
        .buttonStyle(.bordered)
    }

    private func role(_ role: ModelRole) -> some View {
        let selected = jobs.chosenProvider(role)
        let target = jobs.target(role)
        let unsavedEndpoint = editingService == .compatible && endpointDraft != compatibleBase
        let endpointReady = target.provider != .compatible || (hasSavedEndpoint && !unsavedEndpoint)

        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(role.title).fontWeight(.medium)
                Spacer()
                Picker(role.title + "服务", selection: Binding(
                    get: { jobs.chosenProvider(role) },
                    set: { jobs.setProvider($0, for: role) }
                )) {
                    if role != .answer {
                        Text(inheritedProviderLabel(role)).tag(Optional<ModelService>.none)
                    }
                    ForEach(ModelService.allCases, id: \.self) { service in
                        Text(service.rawValue).tag(Optional(service))
                    }
                }
                .labelsHidden()
                .secondaryPicker()
                .accessibilityIdentifier("model.\(role.rawValue).provider")
            }

            HStack(alignment: .top) {
                if selected != nil {
                    ModelPanelModelField(role: role, target: target) { name in
                        jobs.setModel(name, for: role)
                    }
                    .id(selected)
                } else {
                    Text(target.description)
                        .foregroundStyle(Theme.muted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if endpointReady {
                    ConnectionButton(target: target, roleTitle:role.title, hasUnsavedKey: target.provider == editingService && !secret.isEmpty)
                        .id(keyRevisions[target.provider, default: 0])
                        .id(target.provider == .compatible ? compatibleBase : "")
                } else {
                    Button("测试连接") {}.disabled(true)
                        .help("请先在模型服务与密钥中保存 HTTPS 接口地址。")
                }
            }

            ModelPanelNote(ModelUsage.priceLabel(target, ledger:usageStore)).id(rateRevision)
        }
        .padding(.vertical, 3)
        .buttonStyle(.bordered)
    }

    private func inheritedProviderLabel(_ role: ModelRole) -> String {
        switch role {
        case .summary: "使用本机默认模型"
        case .quality: "沿用日常摘要模型"
        case .translation: "沿用播客与会议整理模型"
        default: "沿用复盘问答模型"
        }
    }
}
