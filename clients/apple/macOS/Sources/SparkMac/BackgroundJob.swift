import Foundation
import ServiceManagement

/// A part of Spark that works while the window is closed.
///
/// Not an agent of SMAppService: that one ties the job to the signature of the build that registered it, and launchd then
/// refuses every later build of Spark. This one names only a path, so launchd starts whatever build lies there.
struct BackgroundJob {
    let argument: String
    private let launch: LaunchJob
    /// What launchd shall start it for.
    private let schedule: [String: Any]

    /// Each copy of the app has a job of its own.
    init(name: String, argument: String, schedule: [String: Any], bundle: String = Bundle.main.bundleIdentifier ?? "local.spark2.unpackaged") {
        self.argument = argument
        self.schedule = schedule
        launch = LaunchJob(label: bundle + "." + name)
    }

    func configuration(executable: String, bundle: String?) -> [String: Any] {
        // The first argument is no path, because packaging looks for the path to see whether the window is open.
        var values: [String: Any] = ["Label": launch.label, "Program": executable, "ProgramArguments": ["SparkMac", argument],
                                     "RunAtLoad": true, "ExitTimeOut": 30, "ProcessType": "Background"]
        // The system settings then show it under the name of Spark.
        if let bundle { values["AssociatedBundleIdentifiers"] = bundle }
        return values.merging(schedule) { $1 }
    }

    private func configuration() throws -> Data {
        guard let executable = Bundle.main.executablePath else { throw CocoaError(.fileNoSuchFile) }
        return try PropertyListSerialization.data(fromPropertyList: configuration(executable: executable, bundle: Bundle.main.bundleIdentifier),
                                                  format: .xml, options: 0)
    }

    var status: SMAppService.Status { launch.isInstalled ? SMAppService.statusForLegacyPlist(at: launch.file) : .notRegistered }

    @MainActor private static var last: Task<Void, any Error>?
    /// A stop and a start take seconds. Two at once could leave a job behind that was just switched off.
    @MainActor private static func inTurn(_ operation: @escaping @MainActor () async throws -> Void) async throws {
        let before = last
        let turn = Task { @MainActor in
            _ = await before?.result
            try await operation()
        }
        last = turn
        try await turn.value
    }

    @MainActor func register() async throws { try await Self.inTurn { try await install() } }

    @MainActor func unregister() async throws {
        try await Self.inTurn {
            try await launch.stop()
            if launch.isInstalled { try FileManager.default.removeItem(at: launch.file) }
        }
    }

    /// Register only what is missing or different, for example after Spark was moved. A job that already runs is left alone.
    @MainActor func renew(while wanted: @escaping @MainActor () -> Bool = { true }) async throws {
        try await Self.inTurn {
            guard wanted() else { return }
            func values(_ data: Data?) -> NSDictionary? {
                data.flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) } as? NSDictionary
            }
            if let current = values(try? configuration()), values(try? Data(contentsOf: launch.file)) == current, await launch.isLoaded { return }
            guard status != .requiresApproval else { return }
            try await install()
        }
    }

    @MainActor private func install() async throws {
        try await launch.stop()
        try FileManager.default.createDirectory(at: launch.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try configuration().write(to: launch.file, options: .atomic)
        do { try await launch.start() } catch {
            // Switched off in the system settings. The window says how to allow it.
            guard status == .requiresApproval else {
                try? FileManager.default.removeItem(at: launch.file)
                throw error
            }
        }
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
        throw LibraryWriter.Failure("后台程序没有停下，请稍后再试。")
    }

    func start() async throws {
        // Right after a stop launchd can refuse for a short time.
        for _ in 0..<5 {
            if (try? await Transcription.command("/bin/launchctl", ["bootstrap", domain, file.path], timeout: 30)) != nil { return }
            if await isLoaded { return }
            try await Task.sleep(for: .seconds(2))
        }
        throw LibraryWriter.Failure("macOS 没有启动后台程序，请稍后再试。")
    }
}
