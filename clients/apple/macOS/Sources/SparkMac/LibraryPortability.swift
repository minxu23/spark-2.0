import Darwin
import Foundation

enum LibraryPortability {
    struct Identity: Codable, Equatable, Sendable {
        let version: Int
        let uuid: UUID

        init(_ uuid: UUID) {
            version = 1
            self.uuid = uuid
        }
    }

    // Keep the interchange schema independent of Subscription and its private, device-local fields.
    struct Definition: Codable, Hashable, Sendable {
        let kind: String
        let address: String
        let format: String?
        let skipShorts: Bool?

        private var displayName: String {
            address.dropFirst("https://".count).split(separator: "/").joined(separator: " · ")
        }

        fileprivate var key: SourceKey { SourceKey(kind: kind, address: address) }

        fileprivate func makeSubscription() -> Subscription? {
            guard let validated, let url = URL(string: validated.address) else { return nil }
            return Subscription(title: validated.displayName, kind: validated.kind, url: url,
                                automatic: false, download: false, format: validated.format, skipShorts: validated.skipShorts)
        }

        fileprivate var validated: Self? {
            guard ["信息", "播客", "会议"].contains(kind),
                  format.map({ ["rss", "atom", "article", "youtube", "substack"].contains($0) }) ?? true,
                  let address = LibraryPortability.portableAddress(address) else { return nil }
            return Self(kind: kind, address: address, format: format, skipShorts: skipShorts)
        }
    }

    fileprivate struct SourceKey: Hashable {
        let kind: String
        let address: String
    }

    struct Contents: Equatable, Sendable {
        let identity: Identity
        let definitions: [Definition]
        let omitted: Int
    }

    struct ImportPlan: Equatable {
        let additions: [Definition]
        let duplicates: Int
        let adoptIdentity: UUID?

        var canApply: Bool { !additions.isEmpty || adoptIdentity != nil }
    }

    private static let maxDefinitions = 10_000
    private static let listLimit = 4 * 1024 * 1024
    private static let directoryFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC
    private static let invalidPackage = LibraryWriter.Failure("无法读取迁移包。请检查文件结构与格式版本。")
    private static let changed = LibraryWriter.Failure("迁移内容已变化，请重新预览。")
    // Match complete hostnames, including for multi-label public suffixes and shared hosting.
    private static let publicFeedHosts: Set<String> = [
        "www.swift.org", "news.ycombinator.com", "feeds.bbci.co.uk", "feeds.npr.org"
    ]
    private static let publicFeedPaths: [String: Set<String>] = [
        "feeds.npr.org": ["/510289/podcast.xml"]
    ]
    private static let portablePaths: Set<String> = {
        let prefixes = ["", "/blog", "/news", "/podcast", "/podcasts", "/feeds"]
        let endpoints = [
            "/feed", "/feed/", "/feed.xml", "/rss", "/rss/", "/rss.xml",
            "/atom", "/atom/", "/atom.xml", "/index.xml"
        ]
        return Set(prefixes.flatMap { prefix in endpoints.map { prefix + $0 } }).union([
            "/feed/rss", "/feed/rss/", "/feed/rss2", "/feed/rss2/", "/feed/atom", "/feed/atom/"
        ])
    }()

    static func exportContents(uuid: UUID, subscriptions: [Subscription]) -> Contents {
        let rows = subscriptions.map {
            Definition(kind: $0.kind, address: $0.url.absoluteString, format: $0.format, skipShorts: $0.skipShorts)
        }
        return contents(identity: Identity(uuid), definitions: rows)
    }

    private static func contents(identity: Identity, definitions: [Definition]) -> Contents {
        var seen = Set<SourceKey>()
        let accepted = definitions.compactMap(\.validated).filter { seen.insert($0.key).inserted }
        return Contents(identity: identity, definitions: accepted, omitted: definitions.count - accepted.count)
    }

    static func plan(_ contents: Contents, existing: [Subscription], localIdentity: UUID?) -> ImportPlan {
        let known = Set(existing.flatMap { subscription in
            ([subscription.url] + (subscription.priorURLs ?? [])).compactMap { url in
                portableAddress(url.absoluteString).map { SourceKey(kind: subscription.kind, address: $0) }
            }
        })
        let additions = contents.definitions.filter { !known.contains($0.key) }
        return ImportPlan(additions: additions, duplicates: contents.definitions.count - additions.count,
                          adoptIdentity: localIdentity == nil ? contents.identity.uuid : nil)
    }

    // Exact paths only. An arbitrary prefix or suffix can carry private access even beside a public feed name.
    private static func portableAddress(_ raw: String) -> String? {
        let characters = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._/")
        guard raw.utf8.count <= 512, raw.lowercased().hasPrefix("https://"), !raw.dropFirst(8).hasPrefix("/"),
              raw.dropFirst(8).unicodeScalars.allSatisfy(characters.contains),
              var parts = URLComponents(string: raw), parts.scheme?.lowercased() == "https",
              let host = parts.host?.lowercased(), parts.port == nil, parts.user == nil, parts.password == nil
        else { return nil }
        let labels = host.components(separatedBy: ".")
        guard labels.count >= 2, let tld = labels.last, tld.wholeMatch(of: /[a-z]{2,63}/) != nil,
              labels.count == 2 || publicFeedHosts.contains(host),
              !["local", "localhost", "internal", "lan", "home", "corp", "onion", "intranet", "test", "invalid"].contains(tld),
              !["nip.io", "sslip.io", "localtest.me", "lvh.me"].contains(where: { host == $0 || host.hasSuffix("." + $0) }),
              labels.allSatisfy({ label in
                  label.wholeMatch(of: /[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?/) != nil &&
                      !label.hasPrefix("xn--") && !suspectHostLabel(label)
              }) else { return nil }
        let path = parts.percentEncodedPath
        guard portablePaths.contains(path) || publicFeedPaths[host]?.contains(path) == true else { return nil }
        parts.scheme = "https"
        parts.host = host
        return parts.string
    }

    private static func suspectHostLabel(_ label: String) -> Bool {
        let terms = label.split(separator: "-")
        let privateWords: Set<Substring> = [
            "accesskey", "account", "apikey", "auth", "bearer", "credential", "credentials", "internal",
            "intranet", "key", "localhost", "login", "member", "members", "password", "personal", "private",
            "premium", "secret", "session", "sig", "signed", "signature", "subscriber", "subscribers",
            "token", "tokens", "user", "users", "vpn"
        ]
        if !privateWords.isDisjoint(with: terms) ||
            label.firstMatch(of: /(?:^|-)(?:apikey|password|secret|token|private)[0-9a-z]+/) != nil { return true }
        if label.firstMatch(of: /(?:^|-)(?:sk|ghp|gho|ghr|ghs|ghu|xox[baprs])-/) != nil ||
            label.firstMatch(of: /(?:^|-)akia[0-9a-z]{12,}/) != nil { return true }
        if label.firstMatch(of: /[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/) != nil { return true }
        if label.firstMatch(of: /[0-9a-f]{12}|[0-9]{9}/) != nil { return true }
        return terms.contains { $0.utf8.count >= 20 } ||
            (label.contains(where: \.isLetter) && label.filter(\.isNumber).count >= 3)
    }

    static func read(_ location: LibraryLocation) throws -> Contents {
        let root = try openRoot(location)
        let spark = try openDirectory(".spark", in: root)
        let subscriptions = try openDirectory("subscriptions", in: spark)
        let decoder = JSONDecoder()
        // A package can come from someone else. Its files must not be other names of files on this Mac.
        for (folder, name) in [(spark, "library.json"), (subscriptions, "definitions.json")] {
            var info = stat()
            guard fstatat(folder.fileDescriptor, name, &info, AT_SYMLINK_NOFOLLOW) != 0 || info.st_nlink == 1 else { throw LibraryIssue.changed }
        }
        let identity = try decoder.decode(Identity.self, from: LibraryWriter.read(spark.fileDescriptor, "library.json", limit: 4096))
        guard identity.version == 1 else { throw invalidPackage }
        let data = try LibraryWriter.read(subscriptions.fileDescriptor, "definitions.json", limit: listLimit)
        let definitions = try decoder.decode([Definition].self, from: data)
        guard definitions.count <= maxDefinitions else { throw invalidPackage }
        try LibraryWriter.requireCurrentParent(location, path: "migration.md", matching: root.fileDescriptor)
        try requireEntry(".spark", in: root, matches: spark.fileDescriptor)
        try requireEntry("subscriptions", in: spark, matches: subscriptions.fileDescriptor)
        return contents(identity: identity, definitions: definitions)
    }

    static func write(_ contents: Contents, confirmed: Set<Definition>, from source: LibraryLocation,
                      to destination: LibraryLocation, packageID: UUID = UUID()) throws -> URL {
        let selected = contents.definitions.filter(confirmed.contains)
        guard contents.identity.version == 1, selected.count <= maxDefinitions,
              Set(selected) == confirmed,
              Self.contents(identity: contents.identity, definitions: selected).definitions == selected
        else { throw invalidPackage }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let identity = try encoder.encode(contents.identity)
        let definitions = try encoder.encode(selected)
        guard definitions.count <= listLimit else { throw invalidPackage }

        let active = try LibraryWriter.directory(source, "migration.md", create: false).0
        let parent = try openRoot(destination)
        try requireOutside(active, destination: parent)
        let name = "Spark 资料库迁移-" + packageID.uuidString
        let stageName = ".spark-portability-" + UUID().uuidString
        var published = false
        let stage = try createDirectory(stageName, in: parent)
        defer { if !published { removeOwned(stageName, in: parent, file: stage, directory: true) } }
        let spark = try createDirectory(".spark", in: stage)
        defer { if !published { removeOwned(".spark", in: stage, file: spark, directory: true) } }
        let subscriptions = try createDirectory("subscriptions", in: spark)
        defer { if !published { removeOwned("subscriptions", in: spark, file: subscriptions, directory: true) } }
        let header = try newFile("library.json", in: spark)
        defer { if !published { removeOwned("library.json", in: spark, file: header, directory: false) } }
        let list = try newFile("definitions.json", in: subscriptions)
        defer { if !published { removeOwned("definitions.json", in: subscriptions, file: list, directory: false) } }
        try header.write(contentsOf: identity)
        try list.write(contentsOf: definitions)
        try header.synchronize()
        try list.synchronize()
        try LibraryWriter.requireCurrentParent(source, path: "migration.md", matching: active.fileDescriptor)
        try LibraryWriter.requireCurrentParent(destination, path: "migration.md", matching: parent.fileDescriptor)
        try requireOutside(active, destination: parent)
        try requireEntry(stageName, in: parent, matches: stage.fileDescriptor)
        try requireEntry(".spark", in: stage, matches: spark.fileDescriptor)
        try requireEntry("subscriptions", in: spark, matches: subscriptions.fileDescriptor)
        guard LibraryWriter.ownsStage(spark.fileDescriptor, "library.json", file: header.fileDescriptor),
              LibraryWriter.ownsStage(subscriptions.fileDescriptor, "definitions.json", file: list.fileDescriptor),
              try entries(in: stage) == [".spark"],
              try entries(in: spark) == ["library.json", "subscriptions"],
              try entries(in: subscriptions) == ["definitions.json"],
              try LibraryWriter.read(spark.fileDescriptor, "library.json", limit: 4096) == identity,
              try LibraryWriter.read(subscriptions.fileDescriptor, "definitions.json", limit: listLimit) == definitions
        else { throw changed }
        guard renameatx_np(parent.fileDescriptor, stageName, parent.fileDescriptor, name, UInt32(RENAME_EXCL)) == 0 else {
            if errno == EEXIST {
                throw LibraryWriter.Failure("目标已有同名项目。请选择其他位置后重试。")
            }
            throw LibraryIssue.unavailable
        }
        published = true
        return destination.folder.appendingPathComponent(name, isDirectory: true)
    }

    private static func openRoot(_ location: LibraryLocation) throws -> FileHandle {
        let values = try location.folder.resourceValues(forKeys: [.volumeIsLocalKey, .isUbiquitousItemKey])
        guard values.volumeIsLocal == true, values.isUbiquitousItem != true,
              !location.folder.pathComponents.contains(where: { ["CloudStorage", "Mobile Documents"].contains($0) })
        else { throw LibraryWriter.Failure("请选择本机磁盘上的普通文件夹。") }
        return try LibraryWriter.directory(location, "migration.md", create: false).0
    }

    private static func openDirectory(_ name: String, in parent: FileHandle) throws -> FileHandle {
        let fd = openat(parent.fileDescriptor, name, directoryFlags)
        guard fd >= 0 else { throw invalidPackage }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    private static func createDirectory(_ name: String, in parent: FileHandle) throws -> FileHandle {
        guard mkdirat(parent.fileDescriptor, name, 0o700) == 0 else { throw LibraryIssue.unavailable }
        return try openDirectory(name, in: parent)
    }

    private static func newFile(_ name: String, in parent: FileHandle) throws -> FileHandle {
        let fd = openat(parent.fileDescriptor, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW_ANY | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw LibraryIssue.unavailable }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    private static func entries(in directory: FileHandle) throws -> Set<String> {
        let fd = openat(directory.fileDescriptor, ".", directoryFlags)
        guard fd >= 0 else { throw changed }
        guard let stream = fdopendir(fd) else {
            close(fd)
            throw changed
        }
        defer { closedir(stream) }
        var names = Set<String>()
        while true {
            errno = 0
            guard let entry = readdir(stream) else {
                guard errno == 0 else { throw changed }
                return names
            }
            let count = Int(entry.pointee.d_namlen)
            guard let name = withUnsafeBytes(of: &entry.pointee.d_name, {
                String(bytes: $0.prefix(count), encoding: .utf8)
            }) else { throw changed }
            if name != "." && name != ".." { names.insert(name) }
            guard names.count <= 2 else { throw changed }
        }
    }

    private static func status(_ fd: Int32) throws -> stat {
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw changed }
        return info
    }

    private static func sameIdentity(_ lhs: stat, _ rhs: stat) -> Bool {
        lhs.st_dev == rhs.st_dev && lhs.st_ino == rhs.st_ino
    }

    private static func requireEntry(_ name: String, in parent: FileHandle, matches fd: Int32) throws {
        var entry = stat()
        guard fstatat(parent.fileDescriptor, name, &entry, AT_SYMLINK_NOFOLLOW) == 0,
              try sameIdentity(entry, status(fd)) else { throw changed }
    }

    private static func removeOwned(_ name: String, in parent: FileHandle, file: FileHandle, directory: Bool) {
        guard (try? requireEntry(name, in: parent, matches: file.fileDescriptor)) != nil else { return }
        _ = unlinkat(parent.fileDescriptor, name, directory ? AT_REMOVEDIR : 0)
    }

    private static func requireOutside(_ active: FileHandle, destination: FileHandle) throws {
        let source = try status(active.fileDescriptor)
        var current = destination
        while true {
            let info = try status(current.fileDescriptor)
            guard !sameIdentity(info, source) else {
                throw LibraryWriter.Failure("请选择当前资料库之外的保存位置。")
            }
            let ancestor = try openDirectory("..", in: current)
            if try sameIdentity(info, status(ancestor.fileDescriptor)) { return }
            current = ancestor
        }
    }
}

/// Identity is opt-in and lives alongside the local subscription store. The library's files and
/// storageID remain untouched, including when the first portable identity is adopted from a package.
@MainActor
struct LibraryPortabilityState {
    let location: LibraryLocation
    let jobs: LibraryJobs
    let preferences: UserDefaults

    private var storageKey: String { "spark2.subscriptions." + LibraryWriter.hash(location.storageID) }
    private var identityKey: String { storageKey + ".portableIdentity" }

    var identity: UUID? {
        preferences.string(forKey: identityKey).flatMap(UUID.init(uuidString:))
    }

    private func latestSubscriptions() throws -> [Subscription] {
        guard let raw = preferences.object(forKey: storageKey) else { return jobs.subscriptions }
        guard let data = raw as? Data, let rows = try? JSONDecoder().decode([Subscription].self, from: data) else {
            throw LibraryWriter.Failure("当前资料库的订阅清单无法读取。")
        }
        return rows
    }

    func prepareExport() throws -> LibraryPortability.Contents {
        try LibraryPortability.exportContents(uuid: identity ?? UUID(), subscriptions: latestSubscriptions())
    }

    func export(_ approved: LibraryPortability.Contents, confirmed: Set<LibraryPortability.Definition>,
                to destination: LibraryLocation) throws -> URL {
        let latest = try LibraryPortability.exportContents(uuid: identity ?? approved.identity.uuid,
                                                           subscriptions: latestSubscriptions())
        guard latest == approved else { throw LibraryWriter.Failure("订阅或资料库身份已变化，请重新预览。") }
        let result = try LibraryPortability.write(approved, confirmed: confirmed, from: location, to: destination)
        preferences.set(approved.identity.uuid.uuidString, forKey: identityKey)
        return result
    }

    func plan(_ contents: LibraryPortability.Contents) throws -> LibraryPortability.ImportPlan {
        try LibraryPortability.plan(contents, existing: latestSubscriptions(), localIdentity: identity)
    }

    func apply(_ approved: LibraryPortability.Contents, plan confirmed: LibraryPortability.ImportPlan,
               from source: LibraryLocation) throws {
        guard jobs.accepts(location), try LibraryLocation(location.folder) == location else { throw LibraryIssue.changed }
        let current = try LibraryPortability.read(source)
        guard current == approved, try plan(current) == confirmed else {
            throw LibraryWriter.Failure("迁移包或当前订阅已变化，请重新预览。")
        }
        guard confirmed.canApply else { return }
        if !confirmed.additions.isEmpty {
            let additions = confirmed.additions.compactMap { $0.makeSubscription() }
            // Synchronize the live list before appending so a stale window cannot replay its edits.
            if preferences.object(forKey: storageKey) != nil { _ = jobs.scheduledFeeds() }
            jobs.mergeFeeds(additions)
        }
        if let uuid = confirmed.adoptIdentity { preferences.set(uuid.uuidString, forKey: identityKey) }
    }
}
