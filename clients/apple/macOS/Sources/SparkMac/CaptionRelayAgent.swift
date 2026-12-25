import Foundation
import ServiceManagement

/// The background process that keeps fetching while the window is closed, and its switch.
@MainActor enum CaptionRelayAgent {
    nonisolated static let argument = "--relay-captions"
    static let service = SMAppService.agent(plistName: "local.spark2.relay.plist")
    static let buildKey = "spark2.captionRelay.build"
    struct Added: Decodable, Sendable { let id, key: String }
    private struct Remaining: Decodable, Sendable {}

    // MARK: The process

    static func run() async {
        var ending = CaptionRelay.Ending.stopped
        await BackgroundRefresh.runUntilStopped { ending = await work() }
        // launchd starts a program again only when it ended badly. Whoever quits this process has not switched it off.
        if ending == .replaced || ending == .stopped && CaptionRelayStore.own.settings != nil { exit(1) }
    }

    private static func work() async -> CaptionRelay.Ending {
        let store = CaptionRelayStore.own
        guard let settings = store.settings, let api = try? ServiceConnection(address: settings.address, token: settings.key) else { return .stopped }
        let tools = CaptionRelayTools(folder: store.tools)
        let build = currentBuild()
        return await CaptionRelay(api: api, store: store, prepare: { try await tools.prepare(update: $0) }, fetch: CaptionRelay.youtube(tools),
                                  isOutdated: { currentBuild() != build || store.settings != settings }).run()
    }

    /// Changes when another build takes the place of this one.
    nonisolated static func currentBuild() -> String? {
        guard let path = Bundle.main.executablePath, let info = try? FileManager.default.attributesOfItem(atPath: path),
              let number = info[.systemFileNumber] as? Int, let date = info[.modificationDate] as? Date else { return nil }
        return "\(number) \(Int(date.timeIntervalSince1970))"
    }

    // MARK: The switch

    static func register() async throws {
        if service.status == .enabled { try await service.unregister() }
        do { try service.register() } catch {
            // Switched off in the system settings. The panel says how to allow it.
            guard service.status == .requiresApproval else { throw error }
        }
        UserDefaults.standard.set(currentBuild(), forKey: buildKey)
    }

    static func unregister() async throws {
        if service.status != .notRegistered && service.status != .notFound { try await service.unregister() }
    }

    /// macOS ties the background process to the signature of the build that registered it, so a newer Spark registers again.
    static func renew() {
        guard CaptionRelayStore.own.settings != nil, UserDefaults.standard.string(forKey: buildKey) != currentBuild() else { return }
        Task { try? await register() }
    }

    static func enable(_ link: ServiceLink, label: String, store: CaptionRelayStore = .own,
                       register: () async throws -> Void = { try await CaptionRelayAgent.register() }) async throws {
        guard store.settings == nil else { return }
        let added: Added = try await link.api.call("relay_add", ["label": label])
        do {
            try store.save(.init(id: added.id, key: added.key, address: link.api.endpoint.absoluteString,
                                 workspace: link.info.workspace, member: link.info.member))
            try await register()
        } catch {
            try? store.clear()
            let _: Remaining? = try? await link.api.call("relay_remove", ["id": added.id])
            throw error
        }
    }

    /// Return whether the key was withdrawn. The work on this Mac ends in any case.
    static func disable(_ link: ServiceLink?, store: CaptionRelayStore = .own,
                        unregister: () async throws -> Void = { try await CaptionRelayAgent.unregister() }) async throws -> Bool {
        guard let settings = store.settings else { return true }
        try await unregister()
        try store.clear()
        guard let link, owns(link, settings) else { return false }
        do {
            let _: Remaining = try await link.api.call("relay_remove", ["id": settings.id])
            return true
        } catch let gone as ServiceConnection.Failure where gone.reason == "unknown_relay" {
            return true
        } catch {
            return false
        }
    }

    static func owns(_ link: ServiceLink, _ settings: CaptionRelayStore.Settings) -> Bool {
        link.info.workspace == settings.workspace && link.info.member == settings.member
    }
}

/// The separate program that did this before, tools/caption-relay.
enum FormerCaptionRelay {
    private static let label = "dev.spark.caption-relay"
    private static let plist = URL.libraryDirectory.appendingPathComponent("LaunchAgents/\(label).plist")
    private static let folder = URL.applicationSupportDirectory.appendingPathComponent("Spark Caption Relay", isDirectory: true)

    static var isInstalled: Bool { FileManager.default.fileExists(atPath: plist.path) }

    static func remove() async throws {
        let job = "gui/\(getuid())/" + label
        _ = try? await Transcription.command("/bin/launchctl", ["bootout", job], timeout: 60)
        // It needs a moment to end its download. Its files must not go before that.
        for attempt in 0..<20 {
            guard (try? await Transcription.command("/bin/launchctl", ["print", job], timeout: 10)) != nil else { break }
            guard attempt < 19 else { throw LibraryWriter.Failure("旧的代取程序没有停下，请稍后再试。") }
            try await Task.sleep(for: .seconds(1))
        }
        for file in [plist, folder] where FileManager.default.fileExists(atPath: file.path) {
            try FileManager.default.trashItem(at: file, resultingItemURL: nil)
        }
    }
}
