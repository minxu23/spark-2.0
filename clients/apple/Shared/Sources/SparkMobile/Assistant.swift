import Foundation
import Observation
import Security

/// Where the keys of the model services lie, by service.
public protocol KeyStore: Sendable {
    func key(_ name: String) -> String?
    /// An empty key takes it away. False when the keychain did not do it.
    @discardableResult func set(_ key: String, for name: String) -> Bool
}

/// The keychain of this device only: no backup, no iCloud.
public struct KeychainKeys: KeyStore {
    private let service: String

    public init(service: String) { self.service = service }

    private func query(_ name: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: name,
         kSecAttrSynchronizable as String: false]
    }

    public func key(_ name: String) -> String? {
        var result: CFTypeRef?
        guard SecItemCopyMatching(query(name).merging([kSecReturnData as String: true]) { $1 } as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public func set(_ key: String, for name: String) -> Bool {
        guard !key.isEmpty else { return [errSecSuccess, errSecItemNotFound].contains(SecItemDelete(query(name) as CFDictionary)) }
        // Work that goes on in the background needs it on a locked phone.
        return Keychain.put(Data(key.utf8), at: query(name), accessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly)
    }
}

/// 「助手与模型」: which model writes summaries, as the person chose it. Without a choice nothing is asked.
@MainActor @Observable public final class Assistant {
    public typealias Load = @Sendable (URLRequest) async throws -> (data: Data, status: Int)

    private struct Saved: Codable {
        var version = 1
        var provider: ModelChoice.Provider?
        /// Every service keeps its own, so changing back needs no typing.
        var models = [String: String]()
        var base = ""
        var isAutomatic = false
        /// The model for the brief of each service, where the person entered one.
        var briefs: [String: String]?
        var writesBriefs: Bool?
    }

    /// Nil until the person saved one.
    public private(set) var choice: ModelChoice?
    /// Whether new episodes of the subscriptions are worked on without being asked for.
    public var isAutomatic: Bool {
        get { saved.isAutomatic }
        set {
            saved.isAutomatic = newValue
            write()
            if !newValue { automaticEnded?() }
        }
    }
    /// What waits only because of that choice is not wanted any more.
    @ObservationIgnored var automaticEnded: (() -> Void)?
    /// Whether the brief of the day is written when Spark is opened. It is on until the person turns it off.
    public var writesBriefs: Bool {
        get { saved.writesBriefs ?? true }
        set {
            saved.writesBriefs = newValue
            write()
            if !newValue { briefsEnded?() }
        }
    }
    @ObservationIgnored var briefsEnded: (() -> Void)?
    /// The model that writes the brief, with the service and the key of `choice`. Nil without a key or without a name.
    public private(set) var briefChoice: ModelChoice?
    public private(set) var problem: String?

    private var saved = Saved()
    @ObservationIgnored private let file: URL
    @ObservationIgnored private let keys: any KeyStore
    @ObservationIgnored private let load: Load

    init(folder: URL, keys: any KeyStore, load: @escaping Load) {
        (file, self.keys, self.load) = (folder.appending(path: "model.json"), keys, load)
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(Saved.self, from: data), saved.version == 1 { self.saved = saved }
        refresh()
    }

    /// Without cookies, saved passwords, a cache, and never on to another address, which would get the key.
    public nonisolated static let network: Load = { request in
        final class Stay: NSObject, URLSessionTaskDelegate, Sendable {
            func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                            completionHandler: @escaping @Sendable (URLRequest?) -> Void) { completionHandler(nil) }
        }
        let settings = URLSessionConfiguration.ephemeral
        settings.httpCookieStorage = nil
        settings.httpShouldSetCookies = false
        settings.urlCredentialStorage = nil
        settings.urlCache = nil
        let session = URLSession(configuration: settings, delegate: Stay(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    private func refresh() {
        let named = saved.provider.map { ModelChoice(provider: $0, model: saved.models[$0.rawValue] ?? "", base: saved.base) }
        choice = named.flatMap { $0.model.isEmpty || keys.key($0.provider.rawValue) == nil ? nil : $0 }
        briefChoice = choice.flatMap { choice in
            let model = briefModel(choice.provider)
            return model.isEmpty ? nil : ModelChoice(provider: choice.provider, model: model, base: choice.base)
        }
    }

    /// Asks again for a key that a locked phone did not show.
    func reload() { if choice == nil, saved.provider != nil { refresh() } }

    @discardableResult private func write() -> Bool {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            // It holds no key, and a locked phone goes on with its work.
            try JSONEncoder().encode(saved).write(to: file, options: .atomic)
            problem = nil
            return true
        } catch {
            problem = "设置没有存下，请检查剩余空间。"
            return false
        }
    }

    /// What was entered for this service before.
    public func entered(_ provider: ModelChoice.Provider) -> ModelChoice {
        ModelChoice(provider: provider, model: saved.models[provider.rawValue] ?? "", base: saved.base)
    }

    /// The model for the brief: the one entered, else the strong one that is suggested for this service. Empty where nobody can know one.
    public func briefModel(_ provider: ModelChoice.Provider) -> String { saved.briefs?[provider.rawValue] ?? provider.briefSuggestions.first ?? "" }

    /// False when it was not stored. An empty name goes back to the suggestion.
    @discardableResult public func setBriefModel(_ model: String, for provider: ModelChoice.Provider) -> Bool {
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines), old = saved.briefs
        guard model != briefModel(provider) else { return true }
        saved.briefs = (saved.briefs ?? [:]).merging([provider.rawValue: model]) { $1 }
        if model.isEmpty { saved.briefs?[provider.rawValue] = nil }
        let isKept = write()
        if !isKept { saved.briefs = old }
        refresh()
        return isKept
    }

    /// Whether the person still wants this model asked.
    func allows(_ asked: ModelChoice) -> Bool { asked == choice || asked == briefChoice }

    public func hasKey(_ provider: ModelChoice.Provider) -> Bool { keys.key(provider.rawValue)?.isEmpty == false }

    private static func server(_ base: String) -> [String] {
        let address = ModelClient.address(base)
        return [address?.host()?.lowercased() ?? "", String(address?.port ?? 443)]
    }

    /// What is wrong with an entry, before anything is saved or sent.
    public func objection(_ new: ModelChoice, key: String) -> String? {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if new.model.isEmpty { return "请选一个模型，或填模型名。" }
        if new.provider == .compatible, ModelClient.address(new.base) == nil { return "接口地址要以 https:// 开头，到 /v1 为止。" }
        if key.isEmpty, !hasKey(new.provider) { return "请填密钥。" }
        if key.contains(where: \.isWhitespace) || !key.allSatisfy(\.isASCII) { return "密钥里夹着空格或别的字符，请检查一下。" }
        // The old key belongs to the old address.
        if key.isEmpty, new.provider == .compatible, Self.server(new.base) != Self.server(saved.base) {
            return "换了接口地址，请重新填这个地址的密钥。"
        }
        return nil
    }

    /// An empty key keeps the one that is there. Returns what went wrong.
    public func save(_ new: ModelChoice, key: String) -> String? {
        if let objection = objection(new, key: key) { return objection }
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let old = (saved, keys.key(new.provider.rawValue))
        if !key.isEmpty, !keys.set(key, for: new.provider.rawValue) { return "密钥存不进这台设备的钥匙串。" }
        saved.provider = new.provider
        saved.models[new.provider.rawValue] = new.model
        if new.provider == .compatible { saved.base = new.base }
        let isKept = write()
        if !isKept {
            // Otherwise the new key would go to the old address after a restart.
            saved = old.0
            if !key.isEmpty { keys.set(old.1 ?? "", for: new.provider.rawValue) }
        }
        refresh()
        return isKept ? nil : problem
    }

    public func removeKey(_ provider: ModelChoice.Provider) {
        if !keys.set("", for: provider.rawValue) { problem = "密钥没有删掉，请再试一次。" }
        refresh()
        // Another key later is no permission to spend again without being asked.
        if provider == saved.provider, choice == nil, isAutomatic { isAutomatic = false }
    }

    /// One short question to the model, with what is entered and without saving it.
    public func test(_ new: ModelChoice, key: String) async -> (works: Bool, words: String) {
        if let objection = objection(new, key: key) { return (false, objection) }
        let typed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let client = ModelClient(choice: new, key: typed.isEmpty ? keys.key(new.provider.rawValue) ?? "" : typed, load: load)
        do {
            let answer = try await client.complete("只回答两个字：可以", limit: 512, timeout: 60)
            return (true, "连上了，模型回答：" + answer.prefix(20))
        } catch is ModelClient.Interrupted {
            return (false, "没有网络，连上后再试。")
        } catch { return (false, error.localizedDescription) }
    }

    /// The model to ask, or nil when the person has not chosen one.
    var client: ModelClient? { client(for: choice) }
    var briefClient: ModelClient? { client(for: briefChoice) }

    private func client(for choice: ModelChoice?) -> ModelClient? {
        guard let choice, let key = keys.key(choice.provider.rawValue), !key.isEmpty else { return nil }
        return ModelClient(choice: choice, key: key, load: load)
    }
}
