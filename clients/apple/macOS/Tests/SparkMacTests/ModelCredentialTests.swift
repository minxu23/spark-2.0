#if SPARK_KEYCHAIN_DIAGNOSTICS
import Foundation
import Security
import Testing
@testable import SparkMac

struct ModelCredentialTests {
    @Test(.enabled(if:ProcessInfo.processInfo.environment["SPARK_TEST_KEYCHAIN"]=="1"))
    func temporaryKeychain() throws {
        let folder = try WorkflowTests().root()
        let name = "local.spark2.check." + UUID().uuidString
        let url = folder.appendingPathComponent(name+".keychain")
        let password = Data(UUID().uuidString.utf8)
        var keychain: SecKeychain?
        let status = password.withUnsafeBytes {
            SecKeychainCreate(url.path,UInt32($0.count),$0.baseAddress,false,nil,&keychain)
        }
        try #require(status == errSecSuccess)
        let store = try #require(keychain)
        defer { SecKeychainLock(store) }
        let first = ModelCredentials(.router,service:name,storage:store)
        let other = ModelCredentials(.claude,service:name,storage:store)
        #expect(throws:LibraryWriter.Failure.self) { _ = try first.secret() }
        try first.save("sample one")
        try other.save("sample two")
        try first.save("  sample three  ")
        #expect(try first.secret() == "sample three")
        #expect(try other.secret() == "sample two")
        #expect(throws:LibraryWriter.Failure.self) {try first.save(" ")}
        #expect(try first.secret() == "sample three")
    }
}

#endif
