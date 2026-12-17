import AppKit
import ServiceManagement

@MainActor enum BackgroundRefresh {
    static let service = SMAppService.agent(plistName: "local.spark2.refresh.plist")
    static let key = "spark2.background.library"
    static func target(_ defaults: UserDefaults) -> LibraryLocation? {
        guard let data = defaults.data(forKey:key) else { return nil }
        return try? JSONDecoder().decode(LibraryLocation.self, from:data)
    }
    static func configure(_ enabled: Bool, library: LibraryLocation) throws {
        try configure(enabled,library:library,defaults:.standard) { register in
            if register {
                if service.status != .enabled && service.status != .requiresApproval { try service.register() }
            } else if service.status != .notRegistered { try service.unregister() }
        }
    }

    static func configure(_ enabled: Bool, library: LibraryLocation, defaults: UserDefaults,
                          changeRegistration: (Bool) throws -> Void) throws {
        if enabled {
            let data = try JSONEncoder().encode(library)
            try changeRegistration(true)
            defaults.set(data, forKey:key)
        } else {
            defaults.removeObject(forKey:key)
            try changeRegistration(false)
        }
    }

    static func run(_ defaults:UserDefaults, scheduledAt:Date?=nil, update: (@Sendable (Subscription,LocalLibrary) async throws -> Int)? = nil) async {
        guard let location = target(defaults) else { return }
        let jobs = LibraryJobs(location,defaults:defaults)
        let feeds = jobs.subscriptions.filter(\.automatic)
        guard jobs.daily || jobs.weekly || jobs.autoTranscribe || !feeds.isEmpty else { return }
        do {
            let lib = try await LocalLibrary.load(LocalLibrary.scan(location))
            guard target(defaults) == location else { return }
            await jobs.perform(feeds,library:lib,media:nil,automatic:true,scheduledAt:scheduledAt,update:update)
        } catch { jobs.log = ["后台无法打开已授权的资料库，请检查路径和权限。"] }
        jobs.saveStatus()
    }
}

@main @MainActor enum SparkEntry {
    static func main() async {
        if CommandLine.arguments.dropFirst().first == "--episode-worker" {
            await EpisodeWorker.run()
        } else if CommandLine.arguments.contains("--refresh-subscriptions") {
            await BackgroundRefresh.run(.standard)
        } else { SparkMacApp.main() }
    }
}
