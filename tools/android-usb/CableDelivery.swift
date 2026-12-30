import Foundation
import SparkCore
import SparkMobile

// Standalone one-way delivery, built only by prepare.sh --delivery.
// The listener in the build copy is restricted to loopback. The device identity,
// certificate and ledger are read in place. Pending writes use disposable storage.
extension PersonalCatalog {
    func seedDelivery(_ store: PersonalStore) throws {
        guard let original = try store.read(PersonalLedger.self, name) else { throw Problem.unknown }
        ledger = original
    }
}

@main @MainActor final class CableDelivery {
    struct Settings: Decodable {
        let location: LibraryLocation
        let isOn: Bool
    }
    struct Ticket: Encodable {
        let id: String
        let expires: Int
        let state = "allowed"
        let service = ServiceMode.personal.rawValue
    }
    var devices = PersonalDevices()
    var allowed = ""
    var port: UInt16 = 0
    var done = false
    var count = 0, bytes = 0, over = 0, failures = 0, total = 0
    var stamp = ""
    var phase = AndroidCable.State.off
    static func main() async {
        do { try await CableDelivery().deliver() } catch {
            print("EXPORT FAILED", type(of: error))
            exit(1)
        }
    }
    func deliver() async throws {
        let args = CommandLine.arguments
        guard args.count == 5 else { throw PersonalCatalog.Problem.unknown }
        let source = PersonalStore(folder: URL(fileURLWithPath: args[1]))
        guard let settings = try source.read(Settings.self, "settings.json"), settings.isOn,
            settings.location.folder.standardizedFileURL.path == args[2],
            let entries = try source.read(PersonalDevices.self, "devices.json")
        else { throw PersonalCatalog.Problem.unknown }
        let phones = entries.active(Int(Date().timeIntervalSince1970)).filter { $0.label == args[3] }
        guard phones.count == 1 else { throw PersonalCatalog.Problem.unknown }
        devices = entries
        allowed = phones[0].id
        let identity = try PersonalIdentity(Data(contentsOf: source.folder.appendingPathComponent("identity.p12")))
        let scratch = URL(fileURLWithPath: args[4]).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(
            at: scratch, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: scratch) }
        let suite = source.folder.lastPathComponent
        let catalog = PersonalCatalog(
            settings.location, store: PersonalStore(folder: scratch), caches: scratch.appendingPathComponent("out"),
            load: { _ in throw URLError(.notConnectedToInternet) }, discard: { _ in throw URLError(.cancelled) }
        ) { articles in
            PersonalNotes.all(articles, in: ReadingJournal(settings.location, defaults: UserDefaults(suiteName: suite)))
        }
        try await catalog.seedDelivery(source)
        print("SCANNING")
        try await catalog.refresh()
        print("CATALOG", await catalog.tally.articles)
        let server = try PersonalServer(
            identity, port: 0,
            tell: { state in
                Task { @MainActor in if case .ready(let value) = state { self.port = value } }
            }, answer: { req in await self.answer(req, catalog) })
        defer { server.stop() }
        for _ in 0..<100 {
            if port > 0 { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard port != 0 else { throw PersonalCatalog.Problem.unknown }
        let bridge = AndroidCable(port: port) { state in
            DispatchQueue.main.async {
                self.phase = state
                print("USB", state)
            }
        }
        bridge.start()
        defer { bridge.stop() }
        for i in 0..<14400 {
            try await Task.sleep(for: .seconds(1))
            if case .failed = phase { throw PersonalCatalog.Problem.unknown }
            if i % 15 == 0 { print("COUNTS", count, bytes, over, failures, bridge.traffic.1) }
            if done {
                try await Task.sleep(for: .seconds(2))
                print("COMPLETED", total, count, bytes, over, failures, bridge.traffic.1)
                bridge.stop()
                try await Task.sleep(for: .seconds(2))
                return
            }
        }
        throw PersonalCatalog.Problem.unknown
    }
    func answer(_ req: PersonalServer.Request, _ catalog: PersonalCatalog) async -> PersonalServer.Reply {
        do {
            let device = try devices.admit(req.bearer, now: Int(Date().timeIntervalSince1970))
            guard device.id == allowed else { return .refusal(403, "refused") }
            let input = try JSONSerialization.jsonObject(with: req.body) as? [String: Any] ?? [:]
            switch req.operation {
            case "pair_status":
                print("AUTH OK")
                return try .value(Ticket(id: device.id, expires: device.expires))
            case "library":
                var list = try await catalog.list(large: true, since: "", name: "Mac")
                list.gone = []
                list.stamp = "delivery-" + list.stamp
                stamp = list.stamp
                total = list.items?.count ?? 0
                let raw = try JSONEncoder().encode(list)
                guard var output = try JSONSerialization.jsonObject(with: raw) as? [String: Any] else { break }
                output["downloadOnly"] = true
                print("LIST", total)
                return .init(body: try JSONSerialization.data(withJSONObject: output))
            case "article":
                guard let id = input["id"] as? String else { break }
                let article = try await catalog.article(id, large: true)
                count += 1
                over += article.left.count
                if count % 50 == 0 { print("ARTICLES", count, bytes) }
                return try .value(article)
            case "states":
                guard let ids = input["ids"] as? [String], ids.count <= MacShare.batch else { break }
                return try .value(await catalog.states(ids))
            case "file":
                guard let digest = input["digest"] as? String, let offset = input["offset"] as? Int else { break }
                let part = try await catalog.part(of: digest, from: offset)
                bytes += part.count
                return .init(body: part, isFile: true)
            case "download_done":
                // Sent only after the phone saves the completed round. Never accept phone edits.
                guard !stamp.isEmpty, input["stamp"] as? String == stamp else { break }
                print("RECEIPT held/left", input["held"] as? Int ?? -1, input["left"] as? Int ?? -1)
                done = true
                return try .value(["ok": true])
            default: break
            }
            print("WRITE OR UNKNOWN REFUSED")
            return .refusal(403, "refused")
        } catch {
            failures += 1
            print("REQUEST FAILED", type(of: error))
            return .refusal(500, "internal")
        }
    }
}
