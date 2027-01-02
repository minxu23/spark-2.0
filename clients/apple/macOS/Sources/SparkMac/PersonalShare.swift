import AppKit
import Foundation
import Network
import Observation
import SparkCore
import SparkMobile
import SystemConfiguration

/// Spark Personal: this Mac hands its library to the phones and tablets of the same person. Off until the person turns it on.
/// It belongs to the app and not to a window, so it goes on when the window is closed.
@MainActor @Observable final class PersonalShare {
    static let shared = PersonalShare(mux: UsbMux())

    private struct Settings: Codable {
        /// The library that is handed out. Another one that is opened later does not take its place by itself.
        var location: LibraryLocation?
        var isOn = false
    }

    /// Devices may also come from another network. Off until the person turns it on.
    private struct Far: Codable {
        var isOn = false
        /// The last one that Tailscale gave. It stays the same when Tailscale is off for a while.
        var host: String?
    }

    enum Phase: Equatable { case off, starting, on, failed(String) }

    private(set) var phase = Phase.off
    private(set) var folder: LibraryLocation?
    private(set) var devices = PersonalDevices()
    private(set) var link: PairingLink?
    private(set) var linkExpires = 0
    private(set) var tally = PersonalCatalog.Tally()
    /// A look through the library is going on.
    private(set) var isLooking = false
    private(set) var problem: String?
    var isOn: Bool { phase != .off }
    private(set) var allowsFar = false
    /// The address of this Mac in Tailscale now. Nil while Tailscale is off.
    private(set) var farHost: String?
    @ObservationIgnored private var keptFar: String?
    @ObservationIgnored private let findFar: @Sendable () -> String?

    @ObservationIgnored private let store: PersonalStore
    @ObservationIgnored private let caches: URL
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private let port: UInt16
    @ObservationIgnored private let load: Subscriptions.Load
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let discard: PersonalCatalog.Discard
    @ObservationIgnored private var server: PersonalServer?
    @ObservationIgnored private let mux: (any CableMux)?
    /// Dials the devices that are plugged in, while the server answers.
    @ObservationIgnored private var cable: PersonalCable?
    @ObservationIgnored private(set) var androidCable: AndroidCable?
    @ObservationIgnored private var androidGeneration = 0
    private(set) var androidState = AndroidCable.State.off

    func connectAndroid() {
        guard phase == .on, openPort != 0, androidCable == nil else { return }
        androidGeneration += 1
        let generation = androidGeneration
        androidState = .looking
        let connection = AndroidCable(port: openPort) { [weak self] state in
            DispatchQueue.main.async {
                guard let self, self.androidGeneration == generation else { return }
                self.androidState = state
                if !state.running { self.androidCable = nil }
            }
        }
        androidCable = connection
        connection.start()
    }

    func disconnectAndroid() {
        androidGeneration += 1
        androidCable?.stop()
        androidCable = nil
        androidState = .off
    }
    @ObservationIgnored private(set) var catalog: PersonalCatalog?
    /// The work on a batch. A test gives a stand-in here, so that nothing is fetched and no model is asked.
    @ObservationIgnored var performsBatch: PersonalBatches.Perform?
    /// What devices handed over to be done here.
    private(set) var batches: PersonalBatches?
    @ObservationIgnored private var networks: Swift.Task<Void, Never>?
    @ObservationIgnored private var identity: PersonalIdentity?
    /// How the last look through the library ended.
    @ObservationIgnored private var outcome: Result<Void, any Error>?
    @ObservationIgnored private var looking: Task<Void, Never>?
    @ObservationIgnored private var resting: Task<Void, Never>?
    @ObservationIgnored private var renewed = 0
    /// The person turned it on just now, so a phone will soon ask.
    @ObservationIgnored private var isNew = false
    /// Nothing is written over a list of devices that could not be read.
    @ObservationIgnored private var knowsDevices = false
    @ObservationIgnored private var retrying: Task<Void, Never>?
    @ObservationIgnored private(set) var openPort: UInt16 = 0

    init(store: PersonalStore = .own, caches: URL? = nil, defaults: UserDefaults? = .standard, port: UInt16 = MacShare.port,
         load: @escaping Subscriptions.Load = Subscriptions.network, now: @escaping @Sendable () -> Date = { Date() }, discard: @escaping PersonalCatalog.Discard = PersonalCatalog.trash, mux: (any CableMux)? = nil,
         findFar: @escaping @Sendable () -> String? = { PersonalShare.farNumber() }) {
        (self.mux, self.findFar) = (mux, findFar)
        self.discard = discard
        (self.store, self.defaults, self.port, self.load, self.now) = (store, defaults, port, load, now)
        self.caches = caches ?? URL.cachesDirectory.appendingPathComponent("SparkMac/Personal", isDirectory: true)
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName, isDirectory: true)
    }

    private var seconds: Int { Int(now().timeIntervalSince1970) }
    var active: [PersonalDevices.Device] { devices.active(seconds) }
    var request: PersonalDevices.Request? { devices.waiting(seconds) }

    // MARK: The switch

    /// When Spark starts.
    func restore() {
        guard phase == .off, let settings = try? store.read(Settings.self, "settings.json"), settings.isOn, let location = settings.location else { return }
        start(location)
    }

    func turnOn(_ location: LibraryLocation) {
        do { try store.write(Settings(location: location, isOn: true), "settings.json") } catch {
            phase = .failed("没有存下设置，请检查磁盘空间。")
            return
        }
        stop()
        isNew = true
        start(location)
    }

    /// The devices keep their articles, and are known again when it is turned on again.
    func turnOff() {
        do { try store.write(Settings(location: folder, isOn: false), "settings.json") } catch { problem = "没有存下设置，下次打开 Spark 时会再次开启。" }
        stop()
        devices.withdraw()
        keepDevices()
        try? FileManager.default.removeItem(at: caches)
    }

    private func stop() {
        looking?.cancel()
        resting?.cancel()
        retrying?.cancel()
        retrying = nil
        disconnectAndroid()
        server?.stop()
        networks?.cancel()
        batches?.stop()
        batches = nil
        cable?.stop()
        cable = nil
        (server, catalog, looking, resting, link, phase, isLooking, tally) = (nil, nil, nil, nil, nil, .off, false, .init())
    }

    // MARK: From another network

    func allowFar(_ on: Bool) {
        let host = findFar()
        do { try store.write(Far(isOn: on, host: host ?? keptFar), "far.json") } catch { return problem = "没有存下设置，请检查磁盘空间。" }
        (allowsFar, farHost, keptFar) = (on, host, host ?? keptFar)
    }

    /// Looks again, for Tailscale may have been turned on or off.
    func lookFar() {
        guard allowsFar else { return }
        let host = findFar()
        if farHost != host { farHost = host }
        guard let host, host != keptFar else { return }
        keptFar = host
        try? store.write(Far(isOn: true, host: host), "far.json")
    }

    /// What a device that may read is told.
    private var farAddress: String? {
        lookFar()
        return allowsFar && openPort != 0 ? keptFar.map { "https://\($0):\(openPort)" } : nil
    }

    private func start(_ location: LibraryLocation) {
        if let far = try? store.read(Far.self, "far.json") { (allowsFar, keptFar) = (far.isOn, far.host) }
        lookFar()
        (phase, folder, problem, knowsDevices) = (.starting, location, nil, false)
        do {
            // A file that cannot be read is no reason to forget who may read.
            devices = try store.read(PersonalDevices.self, "devices.json") ?? PersonalDevices()
            knowsDevices = true
        } catch { return phase = .failed("读不出已配对的设备，没有开启。请检查磁盘后重试。") }
        let defaults = defaults, store = store
        catalog = PersonalCatalog(location, store: store, caches: caches, load: load, now: now, discard: discard) { articles in
            PersonalNotes.all(articles, in: ReadingJournal(location, defaults: defaults))
        }
        if let defaults {
            let work = PersonalBatchWork(defaults: defaults)
            let library = LibraryWriter.hash(location.storageID)
            batches = try? PersonalBatches(store,
                conditions: { PersonalBatchWork.conditions($0, defaults: defaults, library: library) },
                perform: performsBatch ?? { await work.perform($0, $1, $2) },
                wrote: { NotificationCenter.default.post(name: .personalWrote, object: $0.folder) })
            batches?.board = { LibraryJobs.board($0, defaults: defaults) }
            batches?.keep(devices: Set(active.map(\.id)))
            batches?.start(location)
            networks?.cancel()
            networks = Swift.Task { [weak self] in
                var network: String?
                for await path in NWPathMonitor() where path.status == .satisfied {
                    let now = path.availableInterfaces.map(\.name).joined(separator: " ")
                    if network != nil, network != now { self?.batches?.networkChanged(location) }
                    network = now
                }
            }
        }
        Task {
            // Making the certificate takes a moment the first time.
            let made = await Task.detached(priority: .userInitiated) { try? PersonalIdentity.load(store) }.value
            guard phase == .starting, folder == location, server == nil else { return }
            guard let made else { return phase = .failed("没有生成证书，同步没有开启。请重试。") }
            identity = made
            listen()
        }
    }

    private func listen() {
        guard let identity, isOn, server == nil else { return }
        do {
            server = try PersonalServer(identity, port: port, tell: { [weak self] state in Task { @MainActor in self?.hear(state) } },
                                        answer: { [weak self] request in await self?.answer(request) ?? .refusal(503, "unavailable") })
        } catch {
            phase = .failed("没有在局域网里开启，稍后会自动再试。")
            retry()
        }
    }

    /// A network that comes and goes, or a sleep, may end the listener. The person need not notice.
    private func retry() {
        retrying?.cancel()
        retrying = Task { [weak self] in
            guard (try? await Task.sleep(for: .seconds(20))) != nil else { return }
            self?.listen()
        }
    }

    private func hear(_ state: PersonalServer.State) {
        guard server != nil else { return }
        switch state {
        case .ready(let port):
            (phase, openPort) = (.on, port)
            cable?.stop()
            cable = mux.map { PersonalCable($0, serverPort: port) }
            if isNew, let catalog {
                // While the person takes out the phone, the first look goes on already.
                isNew = false
                look(through: catalog)
                rest(after: 600)
            }
        case .failed(let isTaken):
            disconnectAndroid()
            cable?.stop()
            cable = nil
            server?.stop()
            server = nil
            phase = .failed(isTaken ? "端口\(port)正被另一个程序使用，可能是另一份 Spark。关掉它后会自动开启。" : "没有在局域网里开启。请检查网络，稍后会自动再试。")
            retry()
        case .stopped: break
        }
    }

    // MARK: Devices

    private func keepDevices() {
        guard knowsDevices else { return }
        do { try store.write(devices, "devices.json") } catch { problem = "没有存下设备的变化，请检查磁盘空间。" }
    }

    func pair() {
        guard phase == .on, let identity else { return }
        do {
            var addresses = Self.addresses(openPort)
            if addresses.isEmpty, androidState == .ready || androidState == .active {
                addresses = [URL(string: "https://127.0.0.1:\(openPort)")!]
            }
            guard !addresses.isEmpty else { return problem = "这台 Mac 现在没有连着局域网，手机找不到它。" }
            let code = try devices.issue(seconds)
            link = try PairingLink(service: .personal, route: ServiceRoute(addresses: addresses, certificate: identity.fingerprint), code: code.code)
            (linkExpires, problem) = (code.expires, nil)
            keepDevices()
        } catch { problem = "没有生成二维码，请重试。" }
    }

    func closeCode() {
        link = nil
        devices.withdraw()
        keepDevices()
    }

    func answer(_ request: PersonalDevices.Request, allow: Bool) {
        guard devices.answer(request.id, allow: allow, now: seconds) else { return problem = "这个请求已经过期，请重新生成二维码。" }
        link = nil
        keepDevices()
    }

    func remove(_ device: PersonalDevices.Device) {
        devices.remove(device.id)
        keepDevices()
        // Nothing more is done, or paid for, for a device that was removed.
        batches?.keep(devices: Set(devices.devices.map(\.id)))
    }

    func confirmDeletions() {
        Task {
            do { try await catalog?.confirmDeletions() } catch { problem = "没有存下，请检查磁盘空间。" }
            if let catalog { tally = await catalog.tally }
        }
    }

    func allowTrash() {
        Task {
            do { try await catalog?.allowTrash() } catch { problem = "没有存下，请检查磁盘空间。" }
            if let catalog { tally = await catalog.tally }
        }
    }

    /// Drops a code that nobody used in time.
    func tidy() { if link != nil, linkExpires <= seconds { closeCode() } }

    /// The name that the Mac has in every network comes first, because its numbers change.
    static func addresses(_ port: UInt16) -> [URL] {
        var hosts = [String]()
        if let name = SCDynamicStoreCopyLocalHostName(nil) as String?, !name.isEmpty { hosts.append(name + ".local") }
        let numbers = Self.numbers(on: "en")
        guard !numbers.isEmpty else { return [] }
        return (hosts + numbers.sorted()).prefix(4).compactMap { URL(string: "https://\($0):\(port)") }
    }

    /// Tailscale has an interface of its own. Other networks use the same range too, but not there.
    nonisolated static func farNumber() -> String? { numbers(on: "utun").first(where: FarAddress.isOne) }

    private nonisolated static func numbers(on interface: String) -> [String] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return [] }
        defer { freeifaddrs(list) }
        var numbers = [String]()
        for one in sequence(first: list, next: { $0?.pointee.ifa_next }).compactMap({ $0?.pointee }) {
            guard let address = one.ifa_addr, address.pointee.sa_family == UInt8(AF_INET), String(cString: one.ifa_name).hasPrefix(interface),
                  one.ifa_flags & UInt32(IFF_UP | IFF_RUNNING) == UInt32(IFF_UP | IFF_RUNNING) else { continue }
            var words = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &words, socklen_t(words.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let number = String(decoding: words.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            // An address that it gave itself, because nobody gave it one.
            if !number.hasPrefix("169.254.") { numbers.append(number) }
        }
        return numbers
    }

    // MARK: Answers

    private struct Ticket: Encodable {
        let id: String
        var token: String?
        let state: String
        var digits: String?
        let expires: Int
        var service = ServiceMode.personal.rawValue
        var far: String?
    }

    func answer(_ request: PersonalServer.Request) async -> PersonalServer.Reply {
        do { return try await reply(to: request) } catch let refusal as PersonalDevices.Refusal {
            return .refusal(refusal.status, refusal.reason, expired: refusal.isExpired)
        } catch is LibraryWriter.Conflict { return .refusal(409, "changed") } catch PersonalCatalog.Problem.unknown { return .refusal(404, "not_found") } catch is LibraryIssue {
            problem = "资料库文件夹现在打不开，手机没有同步。请检查磁盘，或重新选择资料库。"
            return .refusal(503, "library_unavailable")
        } catch let error as CocoaError where error.code == .fileWriteOutOfSpace {
            problem = "Mac 的磁盘空间不够，手机没有同步完。"
            return .refusal(507, "disk_full")
        } catch { return .refusal(500, "internal") }
    }

    private func reply(to request: PersonalServer.Request) async throws -> PersonalServer.Reply {
        let input = request.body.isEmpty ? [:] : try JSONSerialization.jsonObject(with: request.body) as? [String: Any] ?? [:], time = seconds
        switch request.operation {
        case "redeem":
            let waiting = try devices.redeem(request.bearer, label: input["label"] as? String ?? "", next: input["next"] as? String ?? "", now: time)
            link = nil
            keepDevices()
            NSApp?.requestUserAttention(.informationalRequest)
            return try .value(Ticket(id: waiting.id, token: input["next"] as? String, state: "waiting", digits: waiting.digits, expires: waiting.expires))
        case "pair_status":
            if let waiting = devices.request(request.bearer, now: time) {
                return try .value(Ticket(id: waiting.id, state: waiting.state.rawValue, digits: waiting.state == .waiting ? waiting.digits : nil, expires: waiting.expires))
            }
            let device = try admit(request.bearer, time)
            return try .value(Ticket(id: device.id, state: "allowed", expires: device.expires, far: farAddress))
        case "pair_leave":
            guard devices.leave(request.bearer) else { throw PersonalDevices.Refusal(status: 403, reason: "access_denied") }
            keepDevices()
            batches?.keep(devices: Set(devices.devices.map(\.id)))
            return try .value(["revoked": true])
        default: break
        }
        guard let operation = MacShare.Operation(rawValue: request.operation) else { return .refusal(404, "unknown_operation") }
        let device = try admit(request.bearer, time)
        guard let catalog else { return .refusal(503, "library_unavailable") }
        rest(after: 600)
        let large = input["large"] as? Bool ?? false
        switch operation {
        case .library:
            guard try await isCurrent(catalog) else { return .refusal(503, "preparing") }
            let since = input["since"] as? String ?? "", list = try await catalog.list(large: large, since: since, name: Self.name)
            tally = await catalog.tally
            // It asks with the stamp of what it has. Only then does it have everything.
            if list.items == nil { devices.synced(device.id, now: time); keepDevices() }
            return try .value(list)
        case .states:
            guard let ids = input["ids"] as? [String], ids.count <= MacShare.batch else { return .refusal(400, "invalid_request") }
            return try .value(await catalog.states(ids))
        case .article:
            guard let id = input["id"] as? String else { return .refusal(400, "invalid_request") }
            return try .value(await catalog.article(id, large: large))
        case .file:
            guard let digest = input["digest"] as? String, let offset = input["offset"] as? Int else { return .refusal(400, "invalid_request") }
            return .init(body: try await catalog.part(of: digest, from: offset), isFile: true)
        case .put:
            guard let digest = input["digest"] as? String, let size = input["size"] as? Int, let offset = input["offset"] as? Int,
                  let data = (input["data"] as? String).flatMap({ Data(base64Encoded: $0) }) else { return .refusal(400, "invalid_request") }
            return try .value(["size": try await catalog.put(digest, size: size, offset: offset, data)])
        case .research, .researchGet, .researchPut:
            // Where the projects are is known after the first look.
            guard try await isCurrent(catalog), let files = await catalog.research else { return .refusal(503, "preparing") }
            return try await research(operation, input, files)
        case .feeds:
            guard let change = try? JSONDecoder().decode(MacShare.FeedChange.self, from: request.body) else { return .refusal(400, "invalid_request") }
            guard let folder, let defaults else { return .refusal(503, "feeds_unavailable") }
            do { return try .value(PersonalFeeds(location: folder, defaults: defaults).answer(change)) } catch PersonalFeeds.Problem.busy { return .refusal(503, "busy") } catch is PersonalFeeds.Problem {
                return .refusal(503, "feeds_unavailable")
            }
        case .taskConditions, .taskSubmit, .taskStatus, .taskCancel, .taskRetry:
            guard let batches, let folder else { return .refusal(503, "tasks_unavailable") }
            batches.keep(devices: Set(active.map(\.id)))
            batches.heard(device.id, folder)
            if operation == .taskConditions { return try .value(batches.now(folder)) }
            if operation != .taskSubmit {
                guard let ask = try? JSONDecoder().decode(BatchTask.Ask.self, from: request.body), ask.requests.count <= 600 else { return .refusal(400, "invalid_request") }
                if operation == .taskCancel { batches.cancel(ask.requests) }
                if operation == .taskRetry { batches.retry(ask.requests, of: device.id, folder) }
                return try .value(BatchTask.Status(tasks: batches.progress(ask.requests, of: device.id)))
            }
            guard let submit = try? JSONDecoder().decode(BatchTask.Submit.self, from: request.body) else { return .refusal(400, "invalid_request") }
            do { return try .value(batches.submit(submit, from: device.id, to: folder)) } catch let problem as BatchLedger.Problem {
                switch problem {
                case .invalid: return .refusal(400, "invalid_request")
                case .changed, .otherLibrary: return .refusal(409, "conditions_changed")
                case .full: return .refusal(503, "tasks_full")
                }
            }
        case .change, .note:
            // The first look goes on for longer than a device waits.
            guard try await isCurrent(catalog) else { return .refusal(503, "preparing") }
            if operation == .change {
                guard let change = try? JSONDecoder().decode(MacShare.Change.self, from: request.body) else { return .refusal(400, "invalid_request") }
                if let reading = change.reading {
                    guard reading.isValid, let location = folder, catalog.location == location else { return .refusal(400, "invalid_request") }
                    let defaults = defaults
                    let bearer = request.bearer
                    return try .value(try await catalog.takeReading(change) {
                        guard self.catalog === catalog, self.folder == location else { throw PersonalCatalog.Problem.unknown }
                        _ = try self.admit(bearer, self.seconds)
                        return ReadingJournal(location, defaults: defaults)
                    })
                }
                let done = try await catalog.take(change)
                tally = await catalog.tally
                return try .value(done)
            }
            guard let note = try? JSONDecoder().decode(MacShare.Note.self, from: request.body), let location = folder else { return .refusal(400, "invalid_request") }
            let defaults = defaults
            return try .value(try await catalog.take(note) { ReadingJournal(location, defaults: defaults) })
        }
    }

    /// Reading the logs takes a moment, so it happens beside the main thread.
    private func research(_ operation: MacShare.Operation, _ input: [String: Any], _ files: InvestmentFiles) async throws -> PersonalServer.Reply {
        let id = input["id"] as? String ?? "", digest = input["text"] as? String
        if operation == .research {
            return try .value(MacShare.Studies(projects: try await Task.detached { try files.studies() }.value))
        }
        if operation == .researchGet {
            if let digest {
                let text = try await Task.detached { files.text(id, digest) }.value
                return try .value(MacShare.StudyPart(text: text.map { Data($0.utf8) }))
            }
            let wanted = Set(input["lines"] as? [String] ?? [])
            return try .value(MacShare.StudyPart(lines: try await Task.detached { try files.studyLines(id, wanted) }.value))
        }
        do {
            if let digest {
                guard let text = Data(base64Encoded: digest) else { return .refusal(400, "invalid_request") }
                try await Task.detached { try files.receiveStudy(id, text: text) }.value
            } else {
                let lines = input["lines"] as? [String] ?? []
                try await Task.detached { try files.receiveStudy(id, lines: lines) }.value
            }
        } catch let problem as InvestmentProblem {
            return .refusal(problem.code, problem.reason)
        }
        // An open window reads the projects again.
        if let folder { NotificationCenter.default.post(name: .personalResearch, object: folder.folder) }
        return try .value(MacShare.StudyPart())
    }

    private func admit(_ token: String, _ time: Int) throws -> PersonalDevices.Device {
        let device = try devices.admit(token, now: time)
        // The thirty days begin anew with every question, but need not be written down each time.
        if time - renewed > 3600 { renewed = time; keepDevices() }
        return device
    }

    /// The first look through a large library takes longer than a device waits for an answer. It asks again then.
    private func isCurrent(_ catalog: PersonalCatalog) async throws -> Bool {
        look(through: catalog)
        for _ in 0..<300 {
            try await Task.sleep(for: .milliseconds(50))
            guard catalog === self.catalog else { return false }
            if let outcome { try outcome.get(); return true }
        }
        return false
    }

    private func look(through catalog: PersonalCatalog) {
        guard looking == nil else { return }
        (outcome, isLooking) = (nil, true)
        looking = Task {
            let result: Result<Void, any Error>
            do { result = .success(try await catalog.refresh()) } catch { result = .failure(error) }
            let count = await catalog.tally
            guard catalog === self.catalog else { return }
            (outcome, looking, isLooking, tally) = (result, nil, false, count)
            if case .success = result { problem = nil }
        }
    }

    /// A library in memory is large. It is given back when no device asked for some time.
    private func rest(after wait: Int) {
        resting?.cancel()
        resting = Task { [weak self] in
            guard (try? await Task.sleep(for: .seconds(wait))) != nil, let catalog = self?.catalog else { return }
            await catalog.keep()
            await catalog.rest()
        }
    }

    static var name: String { Host.current().localizedName ?? "Mac" }
}
