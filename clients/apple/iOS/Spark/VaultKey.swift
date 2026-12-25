import Foundation
import LocalAuthentication
import Security

/// Opens the vault with a face or a finger, when the person wants that. The password always works.
///
/// The data key lies in the keychain of this device only, which gives it out right after a face or a finger was checked
/// and throws it away as soon as another one is added or the passcode is taken away.
nonisolated enum VaultKey {
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.minxu.spark2.beta.vault",
         kSecAttrAccount as String: "key", kSecAttrSynchronizable as String: false]
    }

    /// What this device calls it. Nil where it has none that is set up, or Spark may not use it.
    static var name: String? {
        let context = LAContext()
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) else { return nil }
        return switch context.biometryType { case .faceID: "面容 ID"; case .touchID: "触控 ID"; case .opticID: "虹膜 ID"; default: nil }
    }

    static var isKept: Bool {
        let context = LAContext()
        context.interactionNotAllowed = true
        return [errSecSuccess, errSecInteractionNotAllowed].contains(read(context).status)
    }

    static func forget() { SecItemDelete(query as CFDictionary) }

    /// Asks for the face or the finger once, so that nobody else can turn it on, and so that it is known to work.
    static func confirm() async -> Bool {
        let context = LAContext()
        context.localizedFallbackTitle = ""
        return (try? await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: "以后用它解锁保险箱")) == true
    }

    static func keep(_ key: Data) -> Bool {
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, .biometryCurrentSet, nil) else { return false }
        forget()
        return SecItemAdd(query.merging([kSecValueData as String: key, kSecAttrAccessControl as String: access]) { $1 } as CFDictionary, nil) == errSecSuccess
    }

    /// Nil when the person turned back or it did not work.
    static func read() async -> Data? {
        // The keychain waits for the face, so not on the main thread.
        await Task.detached {
            let context = LAContext()
            context.localizedReason = "解锁保险箱"
            context.localizedFallbackTitle = ""
            return read(context).data
        }.value
    }

    private static func read(_ context: LAContext) -> (status: OSStatus, data: Data?) {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query.merging([kSecReturnData as String: true, kSecUseAuthenticationContext as String: context]) { $1 } as CFDictionary, &result)
        return (status, result as? Data)
    }
}
