import Darwin
import Foundation
import Testing
@testable import SparkMac

final class ModelKeyStoreTests {
    private let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let prefs = UserDefaults(suiteName: testSuite(UUID().uuidString))!
    private var directory: URL { home.appendingPathComponent(".spark/keys") }
    private var file: URL { directory.appendingPathComponent("openrouter.key") }

    init() throws {
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
    }

    deinit {
        prefs.removeObject(forKey: "model.keySource.OpenRouter")
        try? FileManager.default.removeItem(at: home)
    }

    private func store(_ provider: ModelService = .router, env: String? = "synthetic-env") -> ModelKeyStore {
        ModelKeyStore(provider, home: home, defaults: prefs, environment: { _ in env })
    }

    @Test func precedenceAndExplicitSelection() throws {
        let keys = store()
        #expect(keys.environmentName == "OPENROUTER_API_KEY")
        #expect(store(.claude).fileLabel == "~/.spark/keys/anthropic.key")
        #expect(throws: LibraryWriter.Failure.self) { try store(env: nil).secret() }
        #expect(try keys.secret() == "synthetic-env")
        prefs.set("file", forKey: keys.preferenceKey)
        #expect(throws: LibraryWriter.Failure.self) { try keys.secret() }
        try keys.save("synthetic-file", to: .file, replace: false)
        prefs.set("automatic", forKey: keys.preferenceKey)
        #expect(try keys.secret() == "synthetic-file")
        #expect(try store(.claude).secret() == "synthetic-env")
        prefs.set("environment", forKey: keys.preferenceKey)
        #expect(try keys.secret() == "synthetic-env")
        #expect(throws: LibraryWriter.Failure.self) { try store(env: nil).secret() }
        prefs.set("keychain", forKey: keys.preferenceKey)
        #expect(throws: LibraryWriter.Failure.self) { try keys.secret() }
        #expect(throws: LibraryWriter.Failure.self) { try keys.save("new", to:.keychain, replace:true) }
        #expect(throws: LibraryWriter.Failure.self) { try keys.remove(from:.keychain) }
        prefs.set("invalid", forKey: keys.preferenceKey)
        #expect(keys.selectedSource == nil)
        #expect(throws: LibraryWriter.Failure.self) { try keys.secret() }
    }

    @Test func privateCreationAndOverwrite() throws {
        let keys = store()
        try keys.save("fixture", to: .file, replace: false)
        for (path, mode) in [(directory,0o700),(file,0o600)] {
            let attributes = try FileManager.default.attributesOfItem(atPath: path.path)
            #expect(attributes[.posixPermissions] as? Int == mode)
        }
        #expect(throws: ModelKeyStore.ExistingFile.self) { try keys.save("second", to: .file, replace: false) }
        #expect(try keys.secret() == "fixture")
        try keys.save("second", to: .file, replace: true)
        #expect(try keys.secret() == "second")
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["openrouter.key"])
        #expect(prefs.object(forKey: keys.preferenceKey) == nil)
    }

    @Test func unsafeSourcesNeverFallThrough() throws {
        let keys = store()
        try keys.save("fixture", to: .file, replace: false)
        for (path, mode) in [(directory,0o755),(file,0o644)] {
            #expect(chmod(path.path, mode_t(mode)) == 0)
            #expect(throws: LibraryWriter.Failure.self) { try keys.secret() }
            #expect(throws: LibraryWriter.Failure.self) { try keys.save("second", to: .file, replace: true) }
            #expect(chmod(path.path, path == file ? 0o600 : 0o700) == 0)
        }
        for invalid in ["", "fixture\nsecond", String(repeating: "a", count: 4100)] {
            try Data(invalid.utf8).write(to: file)
            do { _ = try keys.secret(); Issue.record("Unexpected fallback") }
            catch { #expect(!error.localizedDescription.contains("fixture")) }
        }
        #expect(throws: LibraryWriter.Failure.self) { try store(.claude, env: "").secret() }
        #expect(throws: LibraryWriter.Failure.self) { try store(.local).secret() }
    }

    @Test(arguments: ["directory","file","hard"])
    func linksAreRejected(kind: String) throws {
        let keys = store()
        try keys.save("fixture", to: .file, replace: false)
        let other = home.appendingPathComponent("other")
        let path = kind == "directory" ? directory : file
        let fm = FileManager.default
        if kind == "hard" {
            try fm.linkItem(at: file, to: other)
        } else {
            try fm.moveItem(at: path, to: other)
            try fm.createSymbolicLink(at: path, withDestinationURL: other)
        }
        #expect(throws: LibraryWriter.Failure.self) { try keys.secret() }
        #expect(throws: LibraryWriter.Failure.self) { try keys.save("second", to: .file, replace: true) }
    }
}
