import CryptoKit
import Foundation
import Security
import SparkCore
import SparkMobile

/// Where Spark Personal keeps what it needs: its certificate, the devices of the person, and its record of the library.
/// Every copy of the app has its own, so a test copy never answers the phone of the person.
struct PersonalStore: Sendable {
    let folder: URL

    static let own = Self(folder: URL.applicationSupportDirectory
        .appendingPathComponent("SparkMac/Personal", isDirectory: true)
        .appendingPathComponent(Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName, isDirectory: true))

    /// Nil when there is none. Throws when it is there and cannot be read, so that nobody writes over it.
    func read<T: Decodable>(_ type: T.Type, _ name: String) throws -> T? {
        do { return try JSONDecoder().decode(type, from: Data(contentsOf: folder.appendingPathComponent(name))) } catch CocoaError.fileReadNoSuchFile { return nil }
    }

    func write(_ value: some Encodable, _ name: String) throws { try write(JSONEncoder().encode(value), name) }

    func write(_ data: Data, _ name: String) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        let fresh = folder.appendingPathComponent("." + UUID().uuidString)
        guard manager.createFile(atPath: fresh.path, contents: data, attributes: [.posixPermissions: 0o600]) else { throw CocoaError(.fileWriteUnknown) }
        guard rename(fresh.path, folder.appendingPathComponent(name).path) == 0 else {
            try? manager.removeItem(at: fresh)
            throw CocoaError(.fileWriteUnknown)
        }
    }
}

/// The certificate that this Mac makes for itself. The QR code carries its fingerprint, and a device accepts nothing else.
struct PersonalIdentity: @unchecked Sendable {
    /// Immutable, and made for use by the network on any thread.
    let identity: sec_identity_t
    let fingerprint: String

    enum Problem: Error { case tool, file }
    /// The file itself is what has to stay secret. The system reads no file of this kind without some password.
    private static let password = "spark", name = "identity.p12"

    static func load(_ store: PersonalStore) throws -> Self {
        let file = store.folder.appendingPathComponent(name)
        if !FileManager.default.fileExists(atPath: file.path) { try store.write(make(), name) }
        return try Self(Data(contentsOf: file))
    }

    init(_ bundle: Data) throws {
        var items: CFArray?
        // Never into the keychain, which would ask for a password after every update of Spark.
        let options: [String: Any] = [kSecImportExportPassphrase as String: Self.password, kSecImportToMemoryOnly as String: true]
        guard SecPKCS12Import(bundle as CFData, options as CFDictionary, &items) == errSecSuccess,
              let entry = (items as? [[String: Any]])?.first, let value = entry[kSecImportItemIdentity as String] else { throw Problem.file }
        let secret = value as! SecIdentity
        var certificate: SecCertificate?
        guard SecIdentityCopyCertificate(secret, &certificate) == errSecSuccess, let certificate, let identity = sec_identity_create(secret) else { throw Problem.file }
        self.identity = identity
        fingerprint = SparkTransport.fingerprint(SecCertificateCopyData(certificate) as Data)
    }

    private static func make() throws -> Data {
        let place = FileManager.default.temporaryDirectory.appendingPathComponent("SparkPersonal-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: place) }
        func run(_ arguments: [String]) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
            process.arguments = arguments
            process.currentDirectoryURL = place
            (process.standardOutput, process.standardError) = (FileHandle.nullDevice, FileHandle.nullDevice)
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw Problem.tool }
        }
        try run(["req", "-x509", "-newkey", "rsa:2048", "-sha256", "-nodes", "-days", "3650", "-subj", "/CN=Spark Personal", "-keyout", "key.pem", "-out", "cert.pem"])
        try run(["pkcs12", "-export", "-inkey", "key.pem", "-in", "cert.pem", "-out", "identity.p12", "-passout", "pass:" + password])
        return try Data(contentsOf: place.appendingPathComponent("identity.p12"))
    }
}

/// The devices that may read, and the one that asks to. The rules are those of `packages/foundation/devices.py`.
struct PersonalDevices: Codable, Equatable, Sendable {
    static let lifetime = 30 * 86400, window = 300, remembered = 90 * 86400

    struct Device: Codable, Equatable, Identifiable, Sendable {
        let id, secret: String
        let label: String
        var expires: Int
        var seen: Int
        /// When it last had everything of the list.
        var synced: Int?
    }

    struct Request: Codable, Equatable, Identifiable, Sendable {
        enum State: String, Codable, Sendable { case issued, waiting, denied }
        let id, code: String
        var expires: Int
        var state = State.issued
        var secret: String?
        var label = "", digits = ""
    }

    struct Refusal: Error, Equatable {
        let status: Int, reason: String
        var isExpired = false
    }

    private(set) var devices = [Device]()
    private(set) var requests = [Request]()

    static func digest(_ secret: String) -> String { SparkTransport.fingerprint(Data(secret.utf8)) }

    mutating func clean(_ now: Int) {
        devices.removeAll { $0.expires <= now - Self.remembered }
        requests.removeAll { $0.expires <= now }
    }

    func active(_ now: Int) -> [Device] { devices.filter { $0.expires > now } }
    func waiting(_ now: Int) -> Request? { requests.first { $0.state == .waiting && $0.expires > now } }

    /// A new code. Only one is good at a time.
    mutating func issue(_ now: Int) throws -> (code: String, id: String, expires: Int) {
        clean(now)
        // One that was refused stays, so that its phone learns of it.
        requests.removeAll { $0.state != .denied }
        let code = try DeviceCredential.make(), request = Request(id: UUID().uuidString, code: Self.digest(code), expires: now + Self.window)
        requests.append(request)
        return (code, request.id, request.expires)
    }

    mutating func withdraw() { requests.removeAll { $0.state != .denied } }

    mutating func redeem(_ code: String, label: String, next: String, now: Int) throws(Refusal) -> Request {
        clean(now)
        guard let index = requests.firstIndex(where: { $0.code == Self.digest(code) }) else { throw Refusal(status: 403, reason: "invalid_pairing") }
        guard requests[index].state == .issued else { throw Refusal(status: 403, reason: "pairing_used") }
        guard next.wholeMatch(of: /[a-zA-Z0-9_-]{43}/) != nil, next != code, !devices.contains(where: { $0.secret == Self.digest(next) }) else { throw Refusal(status: 400, reason: "invalid_credential") }
        // The name stands beside the button that lets the phone in. Invisible characters could disguise it.
        let hidden: [Unicode.GeneralCategory] = [.control, .format, .lineSeparator, .paragraphSeparator]
        let name = String(String.UnicodeScalarView(label.unicodeScalars.filter { !hidden.contains($0.properties.generalCategory) }.prefix(60))).trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { throw Refusal(status: 400, reason: "invalid_request") }
        requests[index].state = .waiting
        (requests[index].secret, requests[index].label) = (Self.digest(next), name)
        (requests[index].digits, requests[index].expires) = (String(format: "%04d", Int.random(in: 0..<10000)), now + Self.window)
        return requests[index]
    }

    mutating func answer(_ id: String, allow: Bool, now: Int) -> Bool {
        clean(now)
        guard let index = requests.firstIndex(where: { $0.id == id && $0.state == .waiting }), let secret = requests[index].secret else { return false }
        if allow {
            devices.append(Device(id: id, secret: secret, label: requests[index].label, expires: now + Self.lifetime, seen: now))
            requests.remove(at: index)
        } else { requests[index].state = .denied }
        return true
    }

    /// The device with this credential. Every contact gives it another thirty days.
    mutating func admit(_ token: String, now: Int) throws(Refusal) -> Device {
        let secret = Self.digest(token)
        guard let index = devices.firstIndex(where: { $0.secret == secret }) else {
            throw Refusal(status: 403, reason: requests.contains { $0.secret == secret && $0.expires > now } ? "pairing_pending" : "access_denied")
        }
        guard devices[index].expires > now else { throw Refusal(status: 403, reason: "access_denied", isExpired: true) }
        (devices[index].expires, devices[index].seen) = (now + Self.lifetime, now)
        return devices[index]
    }

    func request(_ token: String, now: Int) -> Request? {
        let secret = Self.digest(token)
        return requests.first { $0.secret == secret && $0.expires > now }
    }

    mutating func leave(_ token: String) -> Bool {
        let secret = Self.digest(token), count = devices.count + requests.count
        devices.removeAll { $0.secret == secret }
        requests.removeAll { $0.secret == secret }
        return devices.count + requests.count != count
    }

    mutating func remove(_ id: String) { devices.removeAll { $0.id == id } }
    mutating func synced(_ id: String, now: Int) { if let index = devices.firstIndex(where: { $0.id == id }) { devices[index].synced = now } }
}
