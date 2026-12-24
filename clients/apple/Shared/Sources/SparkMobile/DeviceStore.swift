import Foundation
import Security
import SparkCore

/// What this phone needs to reach its service again after a restart.
public struct SavedDevice: Codable, Sendable, Equatable {
    public let service: ServiceMode
    public let route: ServiceRoute
    public let token: String
    /// The device this one replaces once it is allowed. At most one. It comes back when the new pairing fails.
    let earlier: [SavedDevice]?

    public init(service: ServiceMode, route: ServiceRoute, token: String, earlier: SavedDevice? = nil) {
        self.service = service
        self.route = route
        self.token = token
        self.earlier = earlier.map { [$0] }
    }
}

public protocol DeviceStore: Sendable {
    func load() -> SavedDevice?
    /// False when the credential could not be kept. The connection then ends with the app.
    @discardableResult func save(_ device: SavedDevice) -> Bool
    /// False when a saved credential is still there.
    @discardableResult func clear() -> Bool
    /// True only when there certainly is none, as opposed to one that a locked phone does not show.
    var isEmpty: Bool { get }
}

public extension DeviceStore {
    var isEmpty: Bool { load() == nil }
}

/// The keychain of this device only: no backup, no iCloud, nothing shared with Spark 1.0.
public struct KeychainStore: DeviceStore {
    private let service: String

    public init(service: String) { self.service = service }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: "device", kSecAttrSynchronizable as String: false]
    }

    public func load() -> SavedDevice? {
        var result: CFTypeRef?
        let search = query.merging([kSecReturnData as String: true]) { $1 }
        guard SecItemCopyMatching(search as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        guard let device = try? JSONDecoder().decode(SavedDevice.self, from: data) else {
            clear()
            return nil
        }
        return device
    }

    public var isEmpty: Bool { SecItemCopyMatching(query as CFDictionary, nil) == errSecItemNotFound }

    @discardableResult public func save(_ device: SavedDevice) -> Bool {
        guard clear(), let data = try? JSONEncoder().encode(device) else { return false }
        let item = query.merging([kSecValueData as String: data,
                                  kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]) { $1 }
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    @discardableResult public func clear() -> Bool {
        [errSecSuccess, errSecItemNotFound].contains(SecItemDelete(query as CFDictionary))
    }
}
