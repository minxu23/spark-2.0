import enum SparkMobile.ForeignJSON
import Darwin
import Foundation

/// What this Mac needs to fetch captions for a Spark Cloud that YouTube refuses, and what it is doing now.
/// The window and the background process share these files. The key can do nothing but fetch, and the member can withdraw it.
/// It is not in the keychain: every build has another signature, so macOS would ask for a password that the background process cannot type.
struct CaptionRelayStore: Sendable {
    struct Settings: Codable, Equatable, Sendable {
        let id, key, address, workspace, member: String
    }

    struct Status: Codable, Equatable, Sendable {
        enum Phase: String, Codable, Sendable { case preparing, waiting, fetching, offline, tools, revoked }
        var phase = Phase.preparing
        var process: Int32 = getpid()
        /// When the service last answered.
        var contact: Date?
        var video: String?
        var title: String?
        var audio = false
        /// The last episode that arrived at the service.
        var delivered: String?
        var deliveredAt: Date?
        /// YouTube refused this Mac, and nothing was fetched since.
        var refusedAt: Date?
        var problem: String?

        var isAlive: Bool { process > 0 && (kill(process, 0) == 0 || errno == EPERM) }
    }

    let folder: URL

    /// Each copy of the app has its own preferences, so it gets its own files as well.
    static let own = Self(folder: URL.applicationSupportDirectory
        .appendingPathComponent("SparkMac/CaptionRelay", isDirectory: true)
        .appendingPathComponent(Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName, isDirectory: true))

    var tools: URL { folder.appendingPathComponent("tools", isDirectory: true) }
    private var settingsFile: URL { folder.appendingPathComponent("settings.json") }
    private var statusFile: URL { folder.appendingPathComponent("status.json") }

    var settings: Settings? { read(settingsFile) }
    var status: Status? { read(statusFile) }

    func save(_ settings: Settings) throws { try write(settings, settingsFile) }
    /// Only a display, so a full disk must not stop the work.
    func save(_ status: Status) { try? write(status, statusFile) }

    /// The key goes first. The downloaded programs take about 200 MB, so they go as well.
    func clear() throws {
        for file in [settingsFile, folder] {
            do { try FileManager.default.removeItem(at: file) } catch let error as CocoaError where error.code == .fileNoSuchFile {}
        }
    }

    private func read<T: Decodable>(_ file: URL) -> T? {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    private func write(_ value: some Encodable, _ file: URL) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        let fresh = folder.appendingPathComponent("." + UUID().uuidString)
        guard manager.createFile(atPath: fresh.path, contents: try JSONEncoder().encode(value), attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        guard rename(fresh.path, file.path) == 0 else {
            try? manager.removeItem(at: fresh)
            throw CocoaError(.fileWriteUnknown)
        }
    }
}

/// Asks the service for a video, fetches it from YouTube with the connection of this Mac and brings it back.
/// The service side is packages/foundation/relays.py. It never learns more about this Mac, and this Mac learns only the number of a video.
struct CaptionRelay: Sendable {
    struct Assignment: Decodable, Equatable, Sendable {
        let id, video, want: String
        var titles: Bool? = nil
    }
    private struct Claim: Decodable, Sendable {
        let id, video, want: String?
        let titles: Bool?
    }
    private struct Receipt: Decodable, Sendable { let accepted: Bool }

    enum Catch: Sendable {
        case captions(Data, format: String, duration: Int, title: String)
        case audio(URL, duration: Int, title: String)
    }
    /// An answer about the video that is no failure of a program.
    struct Finding: Error { let reason: String }
    enum Ending: Equatable { case revoked, replaced, stopped }

    typealias Fetch = @Sendable (Assignment, URL, @escaping @Sendable (String) -> Void) async throws -> Catch

    let api: ServiceConnection
    let store: CaptionRelayStore
    var prepare: @Sendable (_ update: Bool) async throws -> Void
    var fetch: Fetch
    /// Whether a newer Spark took the place of this one, or the settings changed.
    var isOutdated: @Sendable () -> Bool = { false }
    var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    var now: @Sendable () -> Date = { Date() }

    static let idle = 60, longestPause = 600
    static let part = 2 * 1024 * 1024
    static let longestAudio = 10 * 3600
    static let mostAudio = 500 * 1024 * 1024

    func run() async -> Ending {
        var status = store.status ?? .init()
        status = .init(contact: status.contact, delivered: status.delivered, deliveredAt: status.deliveredAt, refusedAt: status.refusedAt)
        store.save(status)
        var updateDue = Date.distantPast
        var pause = 0
        while !Task.isCancelled {
            if isOutdated() { return .replaced }
            do {
                // Without the programs no work is taken, so the service does not wait for this Mac.
                if now() >= updateDue {
                    do {
                        try await prepare(true)
                        updateDue = now().addingTimeInterval(86400)
                    } catch {
                        try Task.checkCancellation()
                        updateDue = now().addingTimeInterval(3600)
                        // The older programs still serve. Only a first download is indispensable.
                        try await prepare(false)
                    }
                } else {
                    try await prepare(false)
                }
            } catch {
                if Task.isCancelled { break }
                pause = Self.longer(pause)
                status.phase = .tools
                status.problem = (error as? LibraryWriter.Failure)?.errorDescription ?? "无法下载取字幕的工具，请检查网络。"
                store.save(status)
                try? await sleep(.seconds(pause))
                continue
            }
            do {
                let claim: Claim = try await api.call("relay_claim")
                pause = 0
                status.contact = now()
                status.problem = nil
                guard let id = claim.id, let video = claim.video, let want = claim.want else {
                    status.phase = .waiting
                    store.save(status)
                    try? await sleep(.seconds(Self.idle))
                    continue
                }
                status.phase = .fetching
                status.video = video
                status.title = nil
                status.audio = want == "audio"
                store.save(status)
                do { try await serve(.init(id: id, video: video, want: want, titles: claim.titles), &status) } catch {
                    // Nobody else can take the task for up to an hour, unless it is given back before this process ends.
                    if Task.isCancelled { await Task { try? await giveBack(id) }.value }
                    throw error
                }
            } catch where Self.isRevoked(error) {
                status.phase = .revoked
                status.video = nil
                store.save(status)
                return .revoked
            } catch let lost as ServiceConnection.Failure where lost.code == 409 {
                // Cancelled, or somebody else has it by now.
                try? await sleep(.seconds(5))
            } catch {
                if Task.isCancelled { break }
                pause = Self.longer(pause)
                status.phase = .offline
                status.problem = error.localizedDescription
                store.save(status)
                try? await sleep(.seconds(pause))
            }
            status.video = nil
            status.title = nil
        }
        return .stopped
    }

    private static func longer(_ pause: Int) -> Int { min(longestPause, max(idle, pause * 2)) }

    static func isRevoked(_ error: any Error) -> Bool {
        guard let refusal = error as? ServiceConnection.Failure else { return false }
        // Something between here and the service can also answer 403.
        return [401, 403].contains(refusal.code) && refusal.reason == "access_denied"
    }

    private func serve(_ task: Assignment, _ status: inout CaptionRelayStore.Status) async throws {
        // Without this the Mac could fall asleep in the middle of a download.
        let activity = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled], reason: "代取字幕")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("spark-relay-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let found: Catch
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let (store, known) = (store, status)
            found = try await fetch(task, folder) { title in
                var named = known
                named.title = title
                store.save(named)
            }
        } catch {
            try Task.checkCancellation()
            // A fault of this Mac must reach the service too. Otherwise the task would come back forever.
            let (reason, refused) = Self.reason(error)
            if refused { status.refusedAt = now() }
            store.save(status)
            try await patiently("relay_submit") { ["id": task.id, "error": reason, "refused": refused] }
            return
        }
        // YouTube no longer refuses this Mac, whatever the service says to the file.
        status.refusedAt = nil
        let title: String
        do {
            switch found {
            case .captions(let data, let format, let duration, let name):
                title = name
                try await patiently("relay_submit") {
                    Self.named(["id": task.id, "captions": data.base64EncodedString(), "format": format, "duration": duration], name, task)
                }
            case .audio(let file, let duration, let name):
                title = name
                try await upload(file, duration: duration, title: name, task)
            }
        } catch where Self.isFinal(error) {
            // For example no more space there. Without an answer the same file would be fetched again and again.
            try await giveBack(task.id)
            return
        }
        status.delivered = title.isEmpty ? task.video : title
        status.deliveredAt = now()
        store.save(status)
    }

    /// A service from before this field existed refuses it.
    private static func named(_ payload: [String: Any], _ title: String, _ task: Assignment) -> [String: Any] {
        task.titles == true ? payload.merging(["title": title]) { $1 } : payload
    }

    /// The service offers the task again later, and counts how often.
    private func giveBack(_ id: String) async throws {
        let _: Receipt = try await api.call("relay_submit", ["id": id, "error": "unavailable", "refused": false])
    }

    /// Trying again soon cannot help: the service does not accept this file, or this Mac cannot read it.
    private static func isFinal(_ error: any Error) -> Bool {
        if let refusal = error as? ServiceConnection.Failure { return [400, 413, 507].contains(refusal.code) }
        return error is CocoaError
    }

    private func upload(_ file: URL, duration: Int, title: String, _ task: Assignment) async throws {
        let reader = try FileHandle(forReadingFrom: file)
        defer { try? reader.close() }
        let size = Int(try reader.seekToEnd())
        try reader.seek(toOffset: 0)
        var offset = 0
        while offset < size {
            guard let part = try reader.read(upToCount: Self.part), !part.isEmpty else { throw CocoaError(.fileReadUnknown) }
            let start = offset
            offset += part.count
            let last = offset == size
            try await patiently("relay_audio") {
                Self.named(["id": task.id, "offset": start, "data": part.base64EncodedString(), "last": last, "duration": duration], title, task)
            }
        }
    }

    /// Something was fetched already, so a short failure of the network must not waste it.
    private func patiently(_ operation: String, _ payload: @Sendable () -> [String: Any]) async throws {
        for pause in [5, 15, 45] {
            do {
                let _: Receipt = try await api.call(operation, payload())
                return
            } catch {
                try Task.checkCancellation()
                if Self.isRevoked(error) || Self.isFinal(error) || (error as? ServiceConnection.Failure)?.code == 409 { throw error }
                try await sleep(.seconds(pause))
            }
        }
        let _: Receipt = try await api.call(operation, payload())
    }

    /// The code that the service knows, and whether YouTube refuses this Mac, so that later requests should wait.
    static func reason(_ error: any Error) -> (String, refused: Bool) {
        switch error {
        case let finding as Finding: (finding.reason, false)
        case is YouTubeCaptions.NoTracks: ("no_captions", false)
        case let failure as LibraryWriter.Failure: (failure.sourceIssue?.rawValue ?? "stage_failed", failure.pauseYouTube)
        default: ("unavailable", false)
        }
    }
}

// MARK: - YouTube

extension CaptionRelay {
    /// The same rules for tracks and failures as for the library on this Mac.
    static func youtube(_ tools: CaptionRelayTools) -> Fetch {
        { task, folder, named in
            guard task.video.wholeMatch(of: /[A-Za-z0-9_-]{11}/) != nil else { throw Finding(reason: "stage_failed") }
            guard tools.areInstalled else { throw Finding(reason: "unavailable") }
            let url = URL(string: "https://www.youtube.com/watch?v=" + task.video)!
            let common = ["--ignore-config", "--no-playlist", "--user-agent", "Spark/1.0", "--no-cache-dir"]
            let latest = Latest()
            let list: @Sendable () async throws -> Data = {
                // A question to YouTube took half a minute on a busy Mac.
                let info = try await Transcription.command(tools.program, common + ["--skip-download", "--dump-single-json", "--", url.absoluteString],
                                                           timeout: 270, youtube: .list, search: tools.search)
                await latest.keep(info)
                let title = Self.title(info)
                if !title.isEmpty { named(title) }
                return info
            }
            if task.want == "captions" {
                let (track, info) = try await YouTubeCaptions.confirmedTrack(for: url, list: list)
                try await Transcription.command(tools.program, common + ["--skip-download", track.manual ? "--write-subs" : "--write-auto-subs",
                    "--sub-langs", track.code, "--sub-format", track.format, "-o", folder.appendingPathComponent("video.%(ext)s").path,
                    "--", url.absoluteString], timeout: 270, youtube: .captions, search: tools.search)
                var cues = try OfflineCapture.readTimeline(in: folder, languages: [track.code], format: track.format)
                cues.duration = YouTubeCaptions.duration(info)
                _ = try YouTubeCaptions.checked(cues)
                let data = try Data(contentsOf: folder.appendingPathComponent("video.\(track.code).\(track.format)"))
                return .captions(data, format: track.format, duration: cues.duration ?? 0, title: Self.title(info))
            }
            do {
                _ = try await YouTubeCaptions.confirmedTrack(for: url, list: list)
                throw Finding(reason: "captions_appeared")
            } catch is YouTubeCaptions.NoTracks {}
            let info = await latest.info
            let duration = YouTubeCaptions.duration(info) ?? 0
            guard duration <= Self.longestAudio else { throw Finding(reason: "audio_unavailable") }
            let known = folder.appendingPathComponent("video.json")
            try info.write(to: known)
            // The original language comes first, because a dub can be the smallest track.
            try await Transcription.longDownload(tools.program, common + ["--load-info-json", known.path, "--max-filesize", String(Self.mostAudio),
                "-f", "bestaudio[abr>=48]/bestaudio", "-S", "lang,+abr", "-o", folder.appendingPathComponent("audio.%(ext)s").path],
                timeout: 1800, search: tools.search)
            let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey])
                .filter { $0.lastPathComponent.hasPrefix("audio.") && $0.pathExtension != "part" }
            guard files.count == 1, let values = try? files[0].resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                  values.isRegularFile == true, let size = values.fileSize, (1...Self.mostAudio).contains(size) else {
                throw Finding(reason: "audio_unavailable")
            }
            return .audio(files[0], duration: duration, title: Self.title(info))
        }
    }

    private actor Latest {
        private(set) var info = Data()
        func keep(_ data: Data) { info = data }
    }

    static func title(_ info: Data) -> String {
        let value = (try? ForeignJSON.object(info) as? [String: Any])?["title"] as? String ?? ""
        // The service counts code points.
        return String(String.UnicodeScalarView(value.split(whereSeparator: \.isWhitespace).joined(separator: " ").unicodeScalars.prefix(500)))
    }
}
