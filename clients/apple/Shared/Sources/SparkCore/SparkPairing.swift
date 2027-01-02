import Foundation
import Security

/// Where a service can be reached, and the one certificate to accept there.
/// Without a fingerprint the system's certificate authorities decide. Neither check falls back to the other.
public struct ServiceRoute: Codable, Sendable, Equatable {
    public let addresses: [URL]
    public let certificate: String?

    public init(addresses: [URL], certificate: String? = nil) throws {
        guard (1...4).contains(addresses.count),
              addresses.allSatisfy({ $0.scheme == "https" && (try? SparkV1Client.validateEndpoint($0.absoluteString)) != nil }),
              certificate.map({ $0.wholeMatch(of: /[0-9a-f]{64}/) != nil }) ?? true
        else { throw PairingLink.Problem.damaged }
        self.addresses = addresses
        self.certificate = certificate
    }
}

public extension ServiceRoute {
    /// What stays the same as long as it is the same service: its own certificate, or the names that a public one proves.
    /// The addresses of a computer at home change with its network.
    var place: String { certificate ?? Set(addresses.map { ($0.host()?.lowercased() ?? "") + ":\($0.port ?? 443)" }).sorted().joined(separator: ",") }
}

/// The content of a pairing QR code: `spark2://pair?d=<base64url JSON>`.
/// It holds a one-time code. Read it, drop the text, and never log or send the link itself.
public struct PairingLink: Sendable, Equatable {
    public enum Problem: Error, Equatable, LocalizedError {
        case notPairing, newerVersion, damaged

        public var errorDescription: String? {
            switch self {
            case .notPairing: "这不是 Spark 的配对二维码。"
            case .newerVersion: "这个二维码来自更新版本的 Spark，请先更新手机上的 App。"
            case .damaged: "配对信息不完整，请重新扫描或重新生成二维码。"
            }
        }
    }

    public let service: ServiceMode
    public let route: ServiceRoute
    public let code: String

    public init(service: ServiceMode, route: ServiceRoute, code: String) throws {
        guard code.wholeMatch(of: /[a-zA-Z0-9_-]{43}/) != nil else { throw Problem.damaged }
        self.service = service
        self.route = route
        self.code = code
    }

    private struct Content: Codable {
        var spark = 1
        let service: String
        let at: [String]
        let cert: String?
        let code: String
    }

    private struct Version: Decodable { let spark: Int }

    public init(_ text: String) throws {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.utf8.count <= 4096, let parts = URLComponents(string: text),
              parts.scheme?.lowercased() == "spark2", parts.host?.lowercased() == "pair",
              ["", "/"].contains(parts.path), parts.fragment == nil,
              let items = parts.queryItems, items.count == 1, items[0].name == "d", let encoded = items[0].value
        else { throw Problem.notPairing }
        var base64 = encoded.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        guard let data = Data(base64Encoded: base64),
              let version = try? JSONDecoder().decode(Version.self, from: data), version.spark >= 1
        else { throw Problem.damaged }
        guard version.spark == 1 else { throw Problem.newerVersion }
        guard let content = try? JSONDecoder().decode(Content.self, from: data),
              let service = ServiceMode(rawValue: content.service) else { throw Problem.damaged }
        let addresses = content.at.compactMap(URL.init(string:))
        guard addresses.count == content.at.count else { throw Problem.damaged }
        try self.init(service: service, route: ServiceRoute(addresses: addresses, certificate: content.cert), code: content.code)
    }

    /// The text to encode in a QR code or to copy to another device.
    public func text() throws -> String {
        let encoder = JSONEncoder()
        // A stable order keeps the QR code from changing between redraws.
        encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
        let data = try encoder.encode(Content(service: service.rawValue, at: route.addresses.map(\.absoluteString),
                                              cert: route.certificate, code: code))
        return "spark2://pair?d=" + data.base64URL
    }
}

extension PairingLink: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "PairingLink(\(service.rawValue))" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["service": service]) }
}

private extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

public enum DeviceCredential {
    /// A credential chosen before the request, so that a lost reply can be checked instead of guessed.
    public static func make() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw ServiceFailure(statusCode: 500, serverError: "random_unavailable")
        }
        return Data(bytes).base64URL
    }
}

/// A phone's own view of its pairing. Until `allowed`, the credential opens nothing.
public struct PairingStatus: Decodable, Sendable, Equatable {
    public enum State: String, Decodable, Sendable { case waiting, allowed, denied }

    public let id: String
    public let state: State
    public let digits: String?
    public let expires: Int
    public let service: String
    /// Where the Mac is also reached from another network, while the person allows that there.
    public var far: String?
}

/// An address that Tailscale gives to a computer of the same person. It is the same in every network.
public enum FarAddress {
    /// 100.64.0.0/10, written the plain way only.
    public static func isOne(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false).map { part in UInt8(part).flatMap { String($0) == part ? $0 : nil } }
        guard parts.count == 4, !parts.contains(nil), let second = parts[1] else { return false }
        return parts[0] == 100 && (64...127).contains(second)
    }

    /// What a Mac said. Anything else than such an address is left out.
    public static func url(_ text: String?) -> URL? {
        guard let text, let url = URL(string: text), url.scheme == "https", let host = url.host(), isOne(host), let port = url.port,
              text == "https://\(host):\(port)" else { return nil }
        return url
    }
}

public struct DocumentAttachment: Decodable, Sendable, Equatable {
    public let name: String
    public let data: String
    public let sha256: String
}

public struct DocumentContent: Decodable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let rev: Int
    public let body: String?
    public let archived: Bool
    public let owner: String
    public let attachments: [DocumentAttachment]?
    public let shared: Bool?
    /// Only of a summary that the service wrote about a programme, a meeting or a theme of the owner.
    public let digest: Digest?

    public struct Digest: Decodable, Sendable, Equatable {
        public let kind, category, source: String
    }
}
