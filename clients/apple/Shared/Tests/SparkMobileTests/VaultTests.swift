import CryptoKit
import Foundation
import Testing
@testable import SparkMobile

/// All texts and passwords are synthetic.
@MainActor struct VaultTests {
    nonisolated private static let password = "sample-Pass 1"

    /// Files as Spark 1.0 writes them, with a weak derivation.
    private struct Box {
        let key = SymmetricKey(size: .bits256)
        var files = [String: Data]()

        init(password: String = VaultTests.password, version: Int = 1, iterations: Int = 1000) throws {
            let salt = Data((0..<16).map { UInt8($0) })
            let outer = try VaultFormat.derive(password.precomposedStringWithCanonicalMapping, salt: salt, iterations: iterations)
            let sealed = try AES.GCM.seal(key.withUnsafeBytes { Data($0) }, using: outer, authenticating: Data("SPKVAULT1".utf8))
            files[".vault.json"] = try JSONSerialization.data(withJSONObject: [
                "version": version, "kdf": ["algorithm": "pbkdf2-sha256", "iterations": iterations, "salt": salt.base64EncodedString()],
                "wrapped_key": ["nonce": Data(sealed.nonce).base64EncodedString(), "ciphertext": sealed.ciphertext.base64EncodedString(), "tag": sealed.tag.base64EncodedString()]
            ] as [String: Any])
        }

        mutating func add(_ id: String, _ title: String, added: String = "2026-01-02T03:04:05Z", body: String = "正文。", attachments: [(String, Data)] = [], records: [String: Any] = [:], conflict: Bool = false) throws {
            let all = [("Spark/剪藏/\(title).md", Data(body.utf8))] + attachments
            let package = try JSONSerialization.data(withJSONObject: [
                "format": "spark-vault-item", "version": 1, "title": title, "kind": "clip", "source": "样例", "date": "2026-01-01", "added_at": added, "records": records,
                "files": all.map { ["path": $0.0, "data": $0.1.base64EncodedString()] }
            ] as [String: Any])
            files[id + (conflict ? ".conflict" : "") + ".spark-enc"] = try seal(package, id)
        }

        func seal(_ plain: Data, _ id: String) throws -> Data {
            let sealed = try AES.GCM.seal(plain, using: key, authenticating: Data(("SPKENC1" + id).utf8))
            return Data("SPKENC1".utf8) + Data(sealed.nonce) + sealed.ciphertext + sealed.tag
        }

        func write(to folder: URL) throws -> URL {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for (name, data) in files { try data.write(to: folder.appending(path: name)) }
            return folder
        }
    }

    private func place() -> URL { FileManager.default.temporaryDirectory.appending(path: "spark-vault-" + UUID().uuidString, directoryHint: .isDirectory) }
    private func contents(_ folder: URL) throws -> [String: Data] {
        try Dictionary(uniqueKeysWithValues: FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)).map { ($0, try Data(contentsOf: folder.appending(path: $0))) })
    }

    /// Written by the vault code of Spark 1.0 itself. The Mac's tests have more of them.
    @Test func opensWhatSparkOneWrote() throws {
        let header = #"{"version":1,"kdf":{"algorithm":"pbkdf2-sha256","iterations":1000,"salt":"ICEiIyQlJicoKSorLC0uLw=="},"wrapped_key":{"nonce":"uLm6u7y9vr/AwcLD","ciphertext":"q+KYan5oJkLWu0WTNb9jilbzKqT78W0rWFPXYPIDvNs=","tag":"GTyMiHfmk62F2u2nwmQnog=="}}"#
        let blob = try #require(Data(base64Encoded: "U1BLRU5DMSgpKissLS4vMDEyM77HNzBOVhlCJgyCwKcLXpw="))
        // The same word, its accent written in two ways.
        for password in ["cafe\u{301}", "caf\u{e9}"] {
            let key = try VaultFormat.unlock(Data(header.utf8), password, weakest: 1000)
            #expect(try VaultFormat.decrypt(blob, id: "69453e62c1eea568", key: key).isEmpty)
            // A part of other data counts from where it begins.
            #expect(try VaultFormat.decrypt((Data([1, 2, 3]) + blob).dropFirst(3), id: "69453e62c1eea568", key: key).isEmpty)
            #expect(throws: VaultIssue.damaged) { try VaultFormat.decrypt(blob, id: "69453e62c1eea569", key: key) }
            #expect(throws: VaultIssue.newer) { try VaultFormat.decrypt(Data("SPKENC2".utf8) + blob.dropFirst(7), id: "69453e62c1eea568", key: key) }
        }
        #expect(throws: VaultIssue.wrongPassword) { try VaultFormat.unlock(Data(header.utf8), "cafe", weakest: 1000) }
        // Without the lower limit of the tests it is refused.
        #expect(throws: VaultIssue.damaged) { try VaultFormat.unlock(Data(header.utf8), "cafe\u{301}") }
    }

    @Test func bringsAFolderAndReadsIt() async throws {
        var box = try Box()
        try box.add("00000000000000aa", "较早的一篇", added: "2026-01-01T00:00:00Z")
        try box.add("00000000000000bb", "较新的一篇", added: "2026-02-01T00:00:00Z")
        try box.add("00000000000000bb", "较新的一篇", added: "2026-02-01T00:00:00Z", conflict: true)
        box.files["00000000000000cc.spark-enc"] = Data("SPKENC1 broken".utf8)
        box.files["说明.txt"] = Data("别的文件".utf8)
        let library = place(), root = place()
        defer { for folder in [library, root] { try? FileManager.default.removeItem(at: folder) } }
        let folder = try box.write(to: library.appending(path: "Spark/保险箱")), before = try contents(folder)

        let vault = Vault(root, weakest: 1000)
        await vault.look()
        #expect(vault.isLoaded && vault.count == nil)
        #expect(await vault.unlock(Self.password) == false)
        for chosen in [library, library.appending(path: "Spark"), folder] {
            #expect(await vault.bring(PickedVault(chosen)))
            #expect(vault.count == 4 && vault.problem == nil && !vault.isOpen)
        }
        #expect(try contents(folder) == before)
        // Encrypted as they were, and nothing else.
        #expect(try contents(root.appending(path: "Files")) == before.filter { $0.key != "说明.txt" })
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path(percentEncoded: false)) == ["Files"])
        #expect(try root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)

        #expect(await vault.unlock(Self.password))
        #expect(await until { vault.items != nil })
        let items = try #require(vault.items)
        #expect(items.map(\.title) == ["较新的一篇", "较新的一篇", "较早的一篇", "00000000000000cc"])
        #expect(items.map(\.isCopy) == [true, false, false, false])
        #expect(items.map { $0.problem == nil } == [true, true, true, false])
        #expect(try await vault.article(items[0].id)?.body == "正文。")
        await #expect(throws: VaultIssue.damaged) { try await vault.article(items[3].id) }
        // While it is open nothing takes its place.
        #expect(await vault.bring(PickedVault(folder)) == false)

        vault.lock()
        #expect(!vault.isOpen && vault.items == nil && vault.copyOfKey == nil)
        #expect(try await vault.article(items[0].id) == nil)
        // An older copy that could not be deleted at the time does not come back either.
        try FileManager.default.copyItem(at: root.appending(path: "Files"), to: root.appending(path: ".old-1"))
        await vault.remove()
        #expect(vault.count == nil && vault.isLoaded && vault.problem == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path(percentEncoded: false)).isEmpty)
        #expect(try contents(folder) == before)
    }

    @Test func aBadChoiceLeavesTheOldOne() async throws {
        var good = try Box(), newer = try Box(version: 2), slow = try Box(), headless = try Box()
        for (id, title) in [("00000000000000aa", "甲")] {
            try good.add(id, title); try newer.add(id, title); try slow.add(id, title); try headless.add(id, title)
        }
        slow.files[".vault.json"] = Data(String(decoding: slow.files[".vault.json"]!, as: UTF8.self).replacingOccurrences(of: "1000", with: "2000000000").utf8)
        headless.files[".vault.json"] = nil
        var linked = good
        linked.files["00000000000000aa.spark-enc"] = nil
        let root = place(), all = place()
        defer { for folder in [all, root] { try? FileManager.default.removeItem(at: folder) } }
        let vault = Vault(root, weakest: 1000)
        #expect(await vault.bring(PickedVault(try good.write(to: all.appending(path: "good")))))
        let kept = try contents(root.appending(path: "Files"))

        let link = try linked.write(to: all.appending(path: "linked"))
        try FileManager.default.createSymbolicLink(at: link.appending(path: "00000000000000aa.spark-enc"), withDestinationURL: all.appending(path: "good/00000000000000aa.spark-enc"))
        let cases = [(try newer.write(to: all.appending(path: "newer")), "更新版本"), (try slow.write(to: all.appending(path: "slow")), "已损坏"),
                     (try headless.write(to: all.appending(path: "headless")), ".vault.json"), (link, "不是普通文件"),
                     (try Box().write(to: all.appending(path: "empty")), "没有文章"), (all.appending(path: "nowhere"), "没有找到保险箱")]
        for (folder, words) in cases {
            #expect(await vault.bring(PickedVault(folder)) == false)
            #expect(vault.problem?.contains(words) == true, "\(vault.problem ?? "")")
            #expect(try contents(root.appending(path: "Files")) == kept)
            #expect(try FileManager.default.contentsOfDirectory(atPath: root.path(percentEncoded: false)) == ["Files"])
        }
        #expect(await vault.unlock(Self.password))
    }

    /// Gives its files one after the other, when the test says so.
    private final class SlowSource: VaultSource, @unchecked Sendable {
        let files: [String: Data], gate = DispatchSemaphore(value: 0), asked = DispatchSemaphore(value: 0)
        private let lock = NSLock()
        private var isOver = false
        init(_ files: [String: Data]) { self.files = files }
        func names() -> [String] { Array(files.keys) }
        func read(_ name: String, limit: Int) throws -> Data {
            asked.signal()
            gate.wait()
            if lock.withLock({ isOver }) { throw CocoaError(.userCancelled) }
            return files[name]!
        }
        func cancel() { lock.withLock { isOver = true }; gate.signal() }
        /// Whether a file was asked for. A semaphore may only be waited for outside async code.
        var wasAsked: Bool { asked.wait(timeout: .now()) == .success }
    }

    @Test func copyingCanBeStoppedAndRepeated() async throws {
        var box = try Box()
        try box.add("00000000000000aa", "甲")
        let root = place()
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = Vault(root, weakest: 1000), source = SlowSource(box.files)
        let work = Task { await vault.bring(source) }
        #expect(await until { source.wasAsked })
        // Looking meanwhile, as a page does that is opened again, takes nothing away.
        await vault.look()
        #expect(await vault.bring(SlowSource(box.files)) == false)
        #expect(vault.isBringing)
        vault.stopBringing()
        #expect(await work.value == false)
        #expect(!vault.isBringing && vault.count == nil && vault.problem == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path(percentEncoded: false)).isEmpty)
        let again = SlowSource(box.files)
        for _ in 0..<2 { again.gate.signal() }
        #expect(await vault.bring(again))
        #expect(vault.count == 1)
    }

    @Test func anInterruptedChangeIsMended() async throws {
        var box = try Box()
        try box.add("00000000000000aa", "甲")
        let root = place()
        defer { try? FileManager.default.removeItem(at: root) }
        // Spark ended after the old files had made room and before the new ones took it.
        _ = try box.write(to: root.appending(path: ".old-1"))
        _ = try box.write(to: root.appending(path: ".new-1"))
        let vault = Vault(root, weakest: 1000)
        await vault.look()
        #expect(vault.count == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path(percentEncoded: false)) == ["Files"])
        #expect(await vault.unlock(Self.password))
    }

    @Test func wrongPasswordsCostTimeAlsoAfterARestart() async throws {
        #expect((1...12).map(Vault.cost) == [0, 0, 0, 0, 30, 60, 120, 240, 480, 600, 600, 600])
        var box = try Box(), time = Date(timeIntervalSince1970: 1_000_000)
        try box.add("00000000000000aa", "甲")
        let root = place()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = SlowSource(box.files)
        for _ in 0..<2 { source.gate.signal() }
        let vault = Vault(root, weakest: 1000, now: { time })
        #expect(await vault.bring(source))
        for _ in 0..<4 { #expect(await vault.unlock("wrong") == false) }
        #expect(vault.problem?.contains("后再试") == false)
        #expect(await vault.unlock("wrong") == false)
        #expect(vault.problem?.contains("30 秒后再试") == true)
        let again = Vault(root, weakest: 1000, now: { time })
        await again.look()
        #expect(await again.unlock(Self.password) == false)
        #expect(again.problem?.contains("30 秒后再试") == true)
        // Turned back, the clock makes nobody wait for years.
        time -= 1_000_000
        #expect(await again.unlock(Self.password) == false)
        #expect(again.problem?.contains("30 秒后再试") == true)
        time += 1_000_030
        #expect(await again.unlock(Self.password))
        again.lock()
        #expect(await again.unlock("wrong") == false)
        #expect(again.problem?.contains("后再试") == false)
    }

    @Test func locksWhenOutOfSightAndForgetsLateAnswers() async throws {
        var box = try Box(), time = ContinuousClock.now
        try box.add("00000000000000aa", "甲")
        let root = place(), folder = place()
        defer { for folder in [folder, root] { try? FileManager.default.removeItem(at: folder) } }
        let vault = Vault(root, weakest: 1000, clock: { time })
        #expect(await vault.bring(PickedVault(try box.write(to: folder))))
        #expect(await vault.unlock(Self.password))
        vault.cover()
        #expect(vault.isCovered && vault.isOpen)
        vault.leave()
        time += .seconds(59)
        vault.back()
        #expect(vault.isOpen && !vault.isCovered)
        vault.leave()
        time += .seconds(30)
        // The system says it twice. The first time counts.
        vault.leave()
        time += .seconds(30)
        vault.back()
        #expect(!vault.isOpen && !vault.isCovered && vault.items == nil)

        // Locked while the password was still being tried.
        let work = Task { await vault.unlock(Self.password) }
        // It begins when the test lets go of the main actor and takes several turns. A pause, as in `until`, may miss all of it.
        for _ in 0..<1000 where !vault.isUnlocking { await Task.yield() }
        #expect(vault.isUnlocking)
        vault.lock()
        #expect(await work.value == false)
        #expect(!vault.isOpen && vault.copyOfKey == nil)
        let both = await [Task { await vault.unlock(Self.password) }, Task { await vault.unlock(Self.password) }].asyncValues()
        #expect(both.filter { $0 }.count == 1 && vault.isOpen)
    }

    @Test func aKeptKeyOpensOnlyItsOwnVault() async throws {
        var box = try Box(), other = try Box()
        try box.add("00000000000000aa", "甲")
        try other.add("00000000000000aa", "乙")
        let root = place(), folder = place()
        defer { for folder in [folder, root] { try? FileManager.default.removeItem(at: folder) } }
        let vault = Vault(root, weakest: 1000)
        #expect(await vault.bring(PickedVault(try box.write(to: folder))))
        #expect(await vault.unlock(key: other.key.withUnsafeBytes { Data($0) }) == .wrong)
        #expect(await vault.unlock(key: Data()) == .wrong)
        #expect(!vault.isOpen)
        // Without a file that can be read, nothing is known about the key.
        let file = root.appending(path: "Files/00000000000000aa.spark-enc"), away = root.appending(path: "away")
        try FileManager.default.moveItem(at: file, to: away)
        #expect(await vault.unlock(key: other.key.withUnsafeBytes { Data($0) }) == .untried)
        try FileManager.default.moveItem(at: away, to: file)
        #expect(await vault.unlock(key: box.key.withUnsafeBytes { Data($0) }) == .opened)
        #expect(vault.copyOfKey == box.key.withUnsafeBytes { Data($0) })
        #expect(await until { vault.items?.map(\.title) == ["甲"] })
    }

    @Test func anArticleShowsItsFilesAndWhatWasWritten() throws {
        let png = Data([0x89, 0x50, 0x4e, 0x47]), pdf = Data("%PDF-1".utf8)
        let files: [(String, Data)] = [("Spark/剪藏/合成.md", Data("---\ntitle: 合成\n---\n# 合成\n\n第一段[^1]。\n\n![图](attachments/%E5%9B%BE%201.png)\n\n> ![[内图.png]]\n\n![网图](https://example.com/b.png)\n\n[^1]: 注甲\n\n```\n没有收尾".utf8)),
                                       ("Spark/剪藏/attachments/图 1.png", png), ("内图.png", png), ("Spark/剪藏/attachments/100%.pdf", pdf)]
        let package = try JSONSerialization.data(withJSONObject: [
            "format": "spark-vault-item", "version": 1, "title": "合成", "files": files.map { ["path": $0.0, "data": $0.1.base64EncodedString()] },
            "records": ["excerpts": ["> 摘录一[^1]\n\n[^1]: 注乙", "> 摘录二"], "remark": ["note": "合成备注"]] as [String: Any]
        ] as [String: Any])
        let item = try VaultItem(id: "0123456789abcdef", package: package), texts = item.texts
        #expect(texts.map(\.heading) == [nil, "读后感", "摘录", nil])
        let page = texts[0].page
        // The title above it is not repeated, and the open code block ends with its own text.
        if case .paragraph(let words) = page.blocks[.body]?.first?.kind { #expect(words.hasPrefix("第一段")) } else { Issue.record("没有正文") }
        #expect(page.isGlance && page.pictures == .ready)
        #expect(page.files["图 1.png"] == png && page.files["内图.png"] == png && page.files["100%.pdf"] == pdf)
        #expect(page.footnote("1", in: .body) == "注甲" && texts[2].page.footnote("1", in: .body) == "注乙")
        #expect(item.others(than: texts) == ["100%.pdf"])
        #expect(page.record == ReadingRecord())
    }
}

private extension [Task<Bool, Never>] {
    func asyncValues() async -> [Bool] {
        var all = [Bool]()
        for one in self { all.append(await one.value) }
        return all
    }
}
