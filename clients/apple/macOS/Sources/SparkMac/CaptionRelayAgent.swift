import Foundation
import ServiceManagement

/// The background process that keeps fetching while the window is closed, and its switch.
@MainActor enum CaptionRelayAgent {
    nonisolated static let argument = "--relay-captions"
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

    /// A job of the user, not SMAppService: that one ties the job to the signature of the build that registered it, and launchd
    /// then refuses every later build of Spark. This one names only a path, so launchd starts whatever build lies there.
    /// Each copy of the app has a job of its own.
    private static let job = LaunchJob(label: (Bundle.main.bundleIdentifier ?? "local.spark2") + ".caption-relay")

    static func configuration(label: String, executable: String, bundle: String?) -> [String: Any] {
        // The first argument is no path, because packaging looks for the path to see whether the window is open.
        var values: [String: Any] = ["Label": label, "Program": executable, "ProgramArguments": ["SparkMac", argument], "RunAtLoad": true,
                                     "KeepAlive": ["SuccessfulExit": false], "ThrottleInterval": 60, "ExitTimeOut": 30, "ProcessType": "Background"]
        // The system settings then show it under the name of Spark.
        if let bundle { values["AssociatedBundleIdentifiers"] = bundle }
        return values
    }

    private static func configuration() throws -> Data {
        guard let executable = Bundle.main.executablePath else { throw CocoaError(.fileNoSuchFile) }
        return try PropertyListSerialization.data(fromPropertyList: configuration(label: job.label, executable: executable, bundle: Bundle.main.bundleIdentifier),
                                                  format: .xml, options: 0)
    }

    static var needsApproval: Bool { job.isInstalled && SMAppService.statusForLegacyPlist(at: job.file) == .requiresApproval }

    static func register() async throws {
        try await job.stop()
        try FileManager.default.createDirectory(at: job.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try configuration().write(to: job.file, options: .atomic)
        do { try await job.start() } catch {
            // Switched off in the system settings. The panel says how to allow it.
            guard needsApproval else {
                try? FileManager.default.removeItem(at: job.file)
                throw error
            }
        }
    }

    static func unregister() async throws {
        try await job.stop()
        if job.isInstalled { try FileManager.default.removeItem(at: job.file) }
    }

    /// When Spark was moved, or somebody removed the job.
    static func renew() {
        guard CaptionRelayStore.own.settings != nil else { return }
        Task {
            func values(_ data: Data?) -> NSDictionary? {
                data.flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) } as? NSDictionary
            }
            if let wanted = values(try? configuration()), values(try? Data(contentsOf: job.file)) == wanted, await job.isLoaded { return }
            guard !needsApproval else { return }
            try? await register()
        }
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

/// A background job in the LaunchAgents folder of the user.
struct LaunchJob: Sendable {
    let label: String
    var file: URL { URL.libraryDirectory.appendingPathComponent("LaunchAgents/\(label).plist") }
    private var domain: String { "gui/\(getuid())" }

    var isInstalled: Bool { FileManager.default.fileExists(atPath: file.path) }
    var isLoaded: Bool {
        get async { (try? await Transcription.command("/bin/launchctl", ["print", domain + "/" + label], timeout: 10)) != nil }
    }

    /// Return when its process has really ended, which can take a moment during a download.
    func stop() async throws {
        guard await isLoaded else { return }
        _ = try? await Transcription.command("/bin/launchctl", ["bootout", domain + "/" + label], timeout: 60)
        for _ in 0..<40 {
            guard await isLoaded else { return }
            try await Task.sleep(for: .seconds(1))
        }
        throw LibraryWriter.Failure("后台的代取程序没有停下，请稍后再试。")
    }

    func start() async throws {
        // Right after a stop launchd can refuse for a short time.
        for _ in 0..<5 {
            if (try? await Transcription.command("/bin/launchctl", ["bootstrap", domain, file.path], timeout: 30)) != nil { return }
            if await isLoaded { return }
            try await Task.sleep(for: .seconds(2))
        }
        throw LibraryWriter.Failure("macOS 没有启动后台的代取程序，请稍后再试。")
    }
}

/// The separate program that did this before, tools/caption-relay.
enum FormerCaptionRelay {
    private static let job = LaunchJob(label: "dev.spark.caption-relay")
    private static let folder = URL.applicationSupportDirectory.appendingPathComponent("Spark Caption Relay", isDirectory: true)

    static var isInstalled: Bool { job.isInstalled }

    static func remove() async throws {
        // Its files must not go before its process.
        try await job.stop()
        for file in [job.file, folder] where FileManager.default.fileExists(atPath: file.path) {
            try FileManager.default.trashItem(at: file, resultingItemURL: nil)
        }
    }
}
