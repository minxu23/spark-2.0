import AppKit
import Darwin
import ServiceManagement

@MainActor enum BackgroundRefresh {
    static let job = BackgroundJob(name: "refresh", argument: "--refresh-subscriptions", schedule: ["StartCalendarInterval": ["Minute": 0]])
    /// How builds up to 55 registered it. Its file stays in the app, because macOS needs it to remove such a registration.
    private static let former = SMAppService.agent(plistName: "local.spark2.refresh.plist")
    static let key = "spark2.background.library"

    struct Authorization: Codable, Equatable, Sendable {
        let location: LibraryLocation
        let generation: UUID?
    }

    static func authorization(_ defaults: UserDefaults) -> Authorization? {
        guard let data = defaults.data(forKey:key) else { return nil }
        let decoder = JSONDecoder()
        if let current = try? decoder.decode(Authorization.self, from:data), current.generation != nil {
            return current
        }
        // Older releases stored only the location. Keep that grant until it is changed.
        return (try? decoder.decode(LibraryLocation.self, from:data)).map {
            Authorization(location:$0,generation:nil)
        }
    }

    static func target(_ defaults: UserDefaults) -> LibraryLocation? {
        authorization(defaults)?.location
    }

    static func isCurrent(_ grant:Authorization,defaults:UserDefaults) -> Bool {
        // The app and its launch agent have separate preference caches.
        defaults.synchronize() && authorization(defaults) == grant
    }

    static func configure(_ enabled: Bool, library: LibraryLocation) async throws {
        try await configure(enabled,library:library,defaults:.standard) { register in
            try await removeFormer()
            if register { try await job.renew() } else { try await job.unregister() }
        }
    }

    private static func removeFormer() async throws {
        if [.enabled, .requiresApproval].contains(former.status) { try await former.unregister() }
    }

    /// After an update or a move of Spark. Whoever never switched it on, or forbade it in the system settings, gets nothing.
    static func renew() {
        Task {
            let forbidden = former.status == .requiresApproval
            // Two registrations would work side by side.
            do { try await removeFormer() } catch { return }
            if forbidden { UserDefaults.standard.removeObject(forKey:key) }
            guard target(.standard) != nil else { return }
            try? await job.renew(while: { target(.standard) != nil })
        }
    }

    static func configure(_ enabled: Bool, library: LibraryLocation, defaults: UserDefaults,
                          changeRegistration: (Bool) async throws -> Void) async throws {
        if enabled {
            let data = try JSONEncoder().encode(Authorization(location:library,generation:UUID()))
            let previous = defaults.data(forKey:key)
            defaults.set(data, forKey:key)
            do {
                // RunAtLoad can start the worker as soon as registration succeeds.
                guard defaults.synchronize() else { throw CocoaError(.fileWriteUnknown) }
                try await changeRegistration(true)
            } catch {
                defaults.set(previous, forKey:key)
                _ = defaults.synchronize()
                throw error
            }
        } else {
            defaults.removeObject(forKey:key)
            let saved = defaults.synchronize()
            try await changeRegistration(false)
            guard saved else { throw CocoaError(.fileWriteUnknown) }
        }
    }

    static func runUntilStopped(_ operation: @escaping @MainActor @Sendable () async -> Void) async {
        let previous = signal(SIGTERM,SIG_IGN)
        let work = Task { await operation() }
        let stop = DispatchSource.makeSignalSource(signal:SIGTERM)
        stop.setEventHandler { @Sendable in work.cancel() }
        stop.activate()
        defer {
            _ = signal(SIGTERM,previous)
            stop.cancel()
        }
        await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }
    }

    static func run(_ defaults:UserDefaults, scheduledAt:Date?=nil,
                    update: (@Sendable (Subscription,LocalLibrary) async throws -> Int)? = nil,
                    read:@Sendable (Subscription,LocalLibrary) async throws -> [FeedParser.Entry] = FeedSource.entries) async {
        guard !Task.isCancelled, defaults.synchronize(), let grant = authorization(defaults) else { return }
        let jobs = LibraryJobs(grant.location,defaults:defaults)
        let feeds = jobs.subscriptions.filter(\.automatic)
        guard jobs.daily || jobs.weekly || jobs.autoTranscribe || !feeds.isEmpty else { return }
        await jobs.perform(feeds,library:nil,media:nil,automatic:true,scheduledAt:scheduledAt,
                           grant:grant,update:update,read:read)
    }
}

@main @MainActor enum SparkEntry {
    static func main() async {
        if CommandLine.arguments.dropFirst().first == "--episode-worker" {
            await EpisodeWorker.run()
        } else if CommandLine.arguments.contains("--refresh-subscriptions") {
            await BackgroundRefresh.runUntilStopped { await BackgroundRefresh.run(.standard) }
        } else if CommandLine.arguments.contains(CaptionRelayAgent.argument) {
            await CaptionRelayAgent.run()
        } else if CommandLine.arguments.contains(PhoneExport.argument) {
            exit(await PhoneExport.run(CommandLine.arguments))
        } else { SparkMacApp.main() }
    }
}
