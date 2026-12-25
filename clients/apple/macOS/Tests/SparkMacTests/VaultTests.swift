import AppKit
import CryptoKit
import Foundation
import enum SparkMobile.VaultIssue
import struct SparkMobile.VaultItem
import SwiftUI
import Testing
import WebKit
@testable import SparkMac

/// Made with the vault code of Spark 1.0 and a weak key derivation. All texts are synthetic.
enum VaultFixture {
    struct Vector { let password, header, id, plain, blob: String }

    static let password = "sample-Pass 1"
    static let id = "a6834762ae73f3ca"
    static let header = #"{"version":1,"kdf":{"algorithm":"pbkdf2-sha256","iterations":1000,"salt":"L0OPKkg/OQfxrMJkLgJprQ=="},"wrapped_key":{"nonce":"g2Ds3FKSwedDs846","ciphertext":"7UdNOqmioRENcjtfYOqQpIKpmtkTwHRq2Ygf4aho/Jo=","tag":"MA18kCIP6LNBYJz3uk7hBA=="}}"#
    static let blob = """
        U1BLRU5DMVRJy6dP64tIsqrrxrkGasLTUFTidmiMt8irfiJ9TMMJOZPpkNud8ELYue+0wGO3AFo+pC1KeQAuGWZy7M0gpbrco+043bIy+EbEdqh0JpQ1xITBC5xFwy8LW92g7k2ZhW8/
        4QNMp9LIjk0jcYu5YsU3YFpy4l03wQfRWxq9SrwKU/h5v7u+W1QaRoPGkNH/9eIqP6MIzOi1b0VZ7xo3To4kG89PVTZaDkcQmCGwIIbNr5HmE/s5qK9FR9gDwTJ2Y7dzKW5Rc7Z4F8ER
        qMnzpZEiCVn9GbrFyNZQ9eiqh46k55uBwsufwNywccmOUacnc6tJjt/Lrl4jq8WoX/mTQ94BruXu3EhnIh4TI2y6tqs0XQQ4kLCZgrgrK86nUeYH/y0AytPoqSMLYl2K2fnRmXfSYzFp
        3QrBgJzsSqTQDcCMwDvq9atGueWYaGiD7LtiRNrRLoE5FW2yg0i9iPio+8woTQncia/7vF9SCcEpQXwVsLVaPewS5ZpHcHGAhBWF+tY+T3xsY4cAT0yjz4CiLMsaa7wQ8V8QLziSF2te
        b9I+0NRQhgiGNZ2DqJyM/RrWf8AClG3+3uYuT8dSA0HyWnskAy6vUlCJ8O7eZxp9DI4t8sYrI+ktM88Nu3rgUkvHeNQTh3cp2U1kEhgS4ruiOPw6D2+LCV/7lz3ODETM7oKmUF5A70N0
        yQzd5heGzSCKWZUUKy58rFAaaU9OmXNhayCvgwfQOZ88uyVaVXOWZXvpTjhzy5HN7fPBbsM3bYR3H8h4iSTFI0GEDOUXaF3tv8u4p0cww92jgj+/jkxsOm0Q+PlcWcv14bfhmuaObQTo
        Cjs74q67IdyDPqXJ62P81Q44Ut2Eo66t72U40jlV2mg05lp/CBNsRJdJmQeLK0orFDLYJ5NET4hAIDG7OTqLk+UI9cBliTLOBzOYbD1ZzDAYVmImkcUw7oMEhS4r+p0pEvFKTTpSWuat
        hH45qF5Fm7rno0EVdoZYG7MojFQPMY7IORq/vAx1YMTqkIRn7OEsMGlxsGIEaRny3PLpp/rnUP3AxnVD++gylOGzOs7QHhNxx4eIRjp2+SKkUMdVJdDcsEgpM5cV/pqD5w7JyWDlmRGr
        xGMiPX8B8P8mUA+p6eY7/ec97JOcn/yoXlJ1JPtjJv4uk2v09lcXGumALgMeUl+/nCO3noOUOqDjy2dm+cdYcBhVO85O/nQebgVugmCRd4j5vaDP5XVQ5qOnoojLNy0wnrlskb1l1Fjx
        5ImaXtS5T21dmsD5yAkivjpJuyXzdEb/i+OvIGH6seTDOlY=
        """

    /// The vectors that 1.0 uses to compare its own clients.
    static let vectors: [Vector] = [
        .init(password: "\u{4FDD}\u{9669}\u{7BB1}\u{5BC6}\u{7801}-\u{6D4B}\u{8BD5}1", header: #"{"version":1,"kdf":{"algorithm":"pbkdf2-sha256","iterations":1000,"salt":"AAECAwQFBgcICQoLDA0ODw=="},"wrapped_key":{"nonce":"oKGio6Slpqeoqaqr","ciphertext":"eAX9efC4mU9sSUmboCJVnWjsZNgO4HbjqzgygCnU1mA=","tag":"q7EyP42ob2snqUr6Umvtgg=="}}"#,
              id: "15c27816b4154159", plain: "LS0tCnRpdGxlOiDmtYvor5Xmlofnq6AKLS0tCgojIOagh+mimAoK5q2j5paH6YeM5pyJ5Lit5paH77yM6L+Y5pyJ5qCH54K544CCCg==", blob: "U1BLRU5DMRAREhMUFRYXGBkaG8ZzeX19LRQEQcZNdz9WUbZmlRycGkXOZq69hV1wj2uaj61gWK+uLReVOONjKNa1TngLNj/L+kn6rCfhZ0XkQF32phwmMPGuFr24ewjDvmqYpuCiFZ/IU87652TF"),
        .init(password: "p\u{E4}ssw\u{F6}rd \u{1F510}", header: #"{"version":1,"kdf":{"algorithm":"pbkdf2-sha256","iterations":1000,"salt":"EBESExQVFhcYGRobHB0eHw=="},"wrapped_key":{"nonce":"rK2ur7CxsrO0tba3","ciphertext":"V4B6X7VJ0sCe6vCQ4fEpcGsXhS93+2j8GKWFtdSZU1s=","tag":"zgKt4TGYVCoOnMRnFAed1w=="}}"#,
              id: "c2bb3ccfff6a5dec", plain: "SGVsbG8g8J+RiyB3b3JsZCDwn4yN8J+agAo=", blob: "U1BLRU5DMRwdHh8gISIjJCUmJ6FOTTuvLooIIqovmOSYZS0pqy5KuXYI82WAwvrBKTzaNmHj11JDvrevHQ=="),
        .init(password: "cafe\u{301}", header: #"{"version":1,"kdf":{"algorithm":"pbkdf2-sha256","iterations":1000,"salt":"ICEiIyQlJicoKSorLC0uLw=="},"wrapped_key":{"nonce":"uLm6u7y9vr/AwcLD","ciphertext":"q+KYan5oJkLWu0WTNb9jilbzKqT78W0rWFPXYPIDvNs=","tag":"GTyMiHfmk62F2u2nwmQnog=="}}"#,
              id: "69453e62c1eea568", plain: "", blob: "U1BLRU5DMSgpKissLS4vMDEyM77HNzBOVhlCJgyCwKcLXpw=")
    ]

    static func make(_ root: URL, header: String = header, files: [String: Data]? = nil) throws -> URL {
        let folder = root.appendingPathComponent("Spark/保险箱", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(header.utf8).write(to: folder.appendingPathComponent(".vault.json"))
        for (name, bytes) in try files ?? [id: #require(Data(base64Encoded: blob, options: .ignoreUnknownCharacters))] {
            try bytes.write(to: folder.appendingPathComponent(name + ".spark-enc"))
        }
        return folder
    }
}

@MainActor
struct VaultTests {
    private func snapshot(_ folder: URL) throws -> [String: Data] {
        var result = [String: Data]()
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) {
            result[name] = try Data(contentsOf: folder.appendingPathComponent(name))
        }
        return result
    }

    @Test func opensWhatSparkOneWrote() throws {
        for vector in VaultFixture.vectors {
            let root = try WorkflowTests().root()
            let blob = try #require(Data(base64Encoded: vector.blob))
            _ = try VaultFixture.make(root, header: vector.header, files: [vector.id: blob])
            let box = try #require(VaultBox(near: root))
            let key = try box.unlock(vector.password, weakest: 1000)
            #expect(try box.decrypt(vector.id, key: key) == Data(base64Encoded: vector.plain))
            #expect(throws: VaultBox.Issue.wrongPassword) { try box.unlock(vector.password + "x", weakest: 1000) }
            #expect(throws: VaultBox.Issue.damaged) { try box.unlock(vector.password) }
        }
    }

    @Test func readsAnArticleWithItsPictureAndNotes() throws {
        let root = try WorkflowTests().root()
        let folder = try VaultFixture.make(root), before = try snapshot(folder)
        for place in [root, root.appendingPathComponent("Spark"), folder] { #expect(VaultBox(near: place)?.folder.path == VaultBox(near: root)?.folder.path) }
        let box = try #require(VaultBox(near: root))
        let item = try box.open(VaultFixture.id, key: box.unlock(VaultFixture.password, weakest: 1000))
        #expect(item.summary.title == "合成文章")
        #expect(item.summary.kind == "剪藏")
        #expect(item.body.hasPrefix("# 合成文章\n\n第一段。"))
        #expect(item.attachment("attachments/%E5%9B%BE%201.png")?.bytes.starts(with: [0x89, 0x50]) == true)
        #expect(item.remark == "合成备注")
        #expect(item.excerpts.count == 1)

        let target = try WorkflowTests().root()
        let first = try item.export(to: target, outside: [root]), second = try item.export(to: target, outside: [root])
        #expect(first.lastPathComponent == "合成文章" && second.lastPathComponent == "合成文章 2")
        #expect(try Data(contentsOf: first.appendingPathComponent("合成文章.md")) == item.files[0].bytes)
        #expect(try Data(contentsOf: first.appendingPathComponent("attachments/图 1.png")) == item.files[1].bytes)
        #expect(throws: LibraryWriter.Failure.self) { try item.export(to: root.appendingPathComponent("Spark"), outside: [root]) }
        // The library around the vault is refused too when another library is open.
        let elsewhere = try WorkflowTests().root()
        for place in [root, root.appendingPathComponent("Spark"), folder] {
            #expect(throws: LibraryWriter.Failure.self) { try item.export(to: place, outside: [elsewhere] + box.surroundings) }
        }
        #expect(try snapshot(folder) == before)
    }

    @Test func anArticleReadsLikeTheOthersAndLeavesNoTrace() async throws {
        let dot = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4,
                                                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let picture = try #require(dot.representation(using: .png, properties: [:]))
        let body = "\n# 合成\n\n第一段。\n\n## 小标题\n\n第二段 [链接](https://example.com/a)。\n\n- 一\n- 二\n\n![图](attachments/a.png)\n\n![扫描](attachments/b.tiff)\n\n[第 3 页](attachments/two.pdf#page=3)\n\n![网图](https://example.com/b.png)\n"
        let files = [("Spark/剪藏/合成.md", Data(body.utf8)), ("Spark/剪藏/attachments/a.png", picture),
                     ("Spark/剪藏/attachments/b.tiff", try #require(dot.tiffRepresentation)),
                     ("Spark/剪藏/attachments/one.pdf", Data("%PDF-1".utf8)), ("Spark/剪藏/attachments/two.pdf", Data("%PDF-2".utf8))]
        let package = try JSONSerialization.data(withJSONObject: [
            "format": "spark-vault-item", "version": 1, "title": "合成", "kind": "clip", "source": "样例", "date": "2026-01-02",
            "files": files.map { ["path": $0.0, "data": $0.1.base64EncodedString()] },
            "records": ["excerpts": ["## 2026-01-03\n\n> 摘录一句[^1]\n\n[^1]: 注甲\n\n```\n没有收尾", "> 摘录二句[^1]\n\n[^1]: 注乙"], "remark": ["note": "合成备注\n第二行"]] as [String: Any]
        ] as [String: Any])
        let item = try VaultItem(id: "0123456789abcdef", package: package)
        var layout = ReaderPreferences.Layout()
        layout.size = 20
        layout.line = 2
        layout.gap = 1.5
        var external: URL?, opened: String?
        let style = RichArticle.appearance(kind: "剪藏", style: layout, green: false, palette: .cloud, night: false, trialFonts: [:])
        let page = VaultPage(item: item, sheet: .white, appearance: style, trialFonts: [:], openPDF: { opened = $0.path },
                             external: Binding(get: { external }, set: { external = $0 }), failed: .constant(false))
        let coordinator = page.makeCoordinator(), web = coordinator.makeView()
        web.frame = NSRect(x: 0, y: 0, width: 820, height: 600)
        let window = NSWindow(contentRect: web.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = web
        defer { window.close() }
        for _ in 0..<300 where !coordinator.loaded && coordinator.lastError == nil { try await Task.sleep(for: .milliseconds(30)) }
        try #require(coordinator.loaded, Comment(rawValue: coordinator.lastError ?? "页面未加载"))
        // The numbers set for other articles, exactly.
        let look = try await web.evaluateJavaScript("""
            (() => { const p = getComputedStyle(document.querySelector('article > p')); return [p.fontSize, p.lineHeight, p.marginTop].join() })()
            """) as? String
        #expect(look == "20px,40px,30px")
        #expect(try await web.evaluateJavaScript("document.querySelectorAll('h1').length") as? Int == 1)
        #expect(try await web.evaluateJavaScript("[...document.images].filter(i => i.naturalWidth > 0).length") as? Int == 2)
        let text = try await web.evaluateJavaScript("document.querySelector('main').textContent") as? String ?? ""
        for part in ["合成备注", "摘录一句", "注甲", "注乙", "未加载外部图片", "样例"] { #expect(text.contains(part)) }
        #expect(try await web.evaluateJavaScript("[...document.querySelectorAll('blockquote')].length") as? Int == 2)
        #expect(try await web.evaluateJavaScript("document.querySelector('header > p.meta').innerText") as? String == "备注　合成备注\n第二行")
        _ = try await web.evaluateJavaScript("[...document.querySelectorAll('article a')].find(a => a.textContent === '第 3 页').click(); true")
        for _ in 0..<100 where opened == nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(opened == "Spark/剪藏/attachments/two.pdf")
        // Selected text offers no marks, because there is no place to keep them.
        let hidden = try await web.evaluateJavaScript("""
            getSelection().selectAllChildren(document.querySelector('article > p'))
            document.dispatchEvent(new MouseEvent('mouseup'))
            tools.hidden
            """) as? Bool
        #expect(hidden == true)
        if ReaderPreferences.allowsBrowser {
            _ = try await web.evaluateJavaScript("document.querySelector('article a').click(); true")
            for _ in 0..<100 where external == nil { try await Task.sleep(for: .milliseconds(20)) }
            #expect(external?.absoluteString == "https://example.com/a")
        }
        // The page is emptied when the vault is locked.
        VaultPage.dismantleNSView(web, coordinator: coordinator)
        var rest: String? = text
        for _ in 0..<100 where rest != "" {
            try await Task.sleep(for: .milliseconds(20))
            rest = try? await web.evaluateJavaScript("document.body?.textContent ?? ''") as? String
        }
        #expect(rest == "")
    }

    @Test func refusesChangedFilesAndLinks() throws {
        let root = try WorkflowTests().root()
        var blob = try #require(Data(base64Encoded: VaultFixture.blob, options: .ignoreUnknownCharacters))
        let good = blob
        blob[blob.count - 1] ^= 1
        let folder = try VaultFixture.make(root, files: [VaultFixture.id: blob, "0000000000000001": good, "0000000000000002": Data("SPKENC1".utf8)])
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("0000000000000003.spark-enc"),
                                                   withDestinationURL: folder.appendingPathComponent("0000000000000001.spark-enc"))
        let box = try #require(VaultBox(near: root)), key = try box.unlock(VaultFixture.password, weakest: 1000)
        let ids = try box.list().ids
        #expect(ids.count == 4)
        for id in ids { #expect(throws: VaultBox.Issue.self) { try box.open(id, key: key) } }
    }

    @Test func locksWhenIdleAndWaitsAfterWrongPasswords() async throws {
        let root = try WorkflowTests().root()
        _ = try VaultFixture.make(root)
        var time = ContinuousClock.now
        let session = VaultSession(near: root, weakest: 1000, now: { time })
        await session.unlock(VaultFixture.password)
        #expect(session.unlocked && session.items.map(\.title) == ["合成文章"])
        await session.open(VaultFixture.id)
        #expect(session.item != nil)
        time += .seconds(599)
        session.lockIfIdle()
        #expect(session.unlocked)
        time += .seconds(1)
        session.lockIfIdle()
        #expect(!session.unlocked && session.items.isEmpty && session.item == nil)

        for _ in 0..<5 { await session.unlock("wrong") }
        let again = VaultSession(near: root, weakest: 1000, now: { time })
        await again.unlock(VaultFixture.password)
        #expect(!again.unlocked && again.message.contains("30 秒"))
        time += .seconds(30)
        await again.unlock(VaultFixture.password)
        #expect(again.unlocked)
        again.lock()
    }

    @Test func theWindowSharesOneVaultOfItsLibrary() async throws {
        let root = try WorkflowTests().root()
        let without = Workspace(local: try await LocalLibrary.load(LocalLibrary.scan(LibraryLocation(root))), defaults: UserDefaults(suiteName: testSuite("vault-none")))
        #expect(without.vault != nil && without.vault?.box == nil)
        _ = try VaultFixture.make(root)
        without.reload(try await LocalLibrary.load(LocalLibrary.scan(LibraryLocation(root))))
        #expect(without.vault?.box != nil)
        let workspace = Workspace(local: try await LocalLibrary.load(LocalLibrary.scan(LibraryLocation(root))), defaults: UserDefaults(suiteName: testSuite("vault-page")))
        #expect(workspace.vault?.box != nil && workspace.vault?.unlocked == false)
        // Nothing of the vault may reach the shelf.
        #expect(workspace.local?.articles.isEmpty == true)
        #expect(workspace.showsEmptyLibrary)
        workspace.open(project: VaultPanel.route, fresh: true)
        #expect(!workspace.showsEmptyLibrary)
        #expect(workspace.route.space == .library && workspace.route.project == VaultPanel.route)
    }

    @Test func theFolderChosenForALibraryIsRemembered() throws {
        let root = try WorkflowTests().root(), other = try WorkflowTests().root()
        let folder = try VaultFixture.make(root)
        let defaults = try #require(UserDefaults(suiteName: testSuite("vault-chosen")))
        let session = VaultSession(near: other, memory: (defaults, "a"))
        #expect(session.box == nil)
        session.choose(other)
        #expect(session.box == nil && defaults.string(forKey: "a") == nil)
        session.choose(root)
        #expect(session.box != nil)
        #expect(VaultSession(near: other, memory: (defaults, "a")).box?.folder.lastPathComponent == folder.lastPathComponent)
        #expect(VaultSession(near: other, memory: (defaults, "b")).box == nil)
        // Also before a vault of the library itself.
        _ = try VaultFixture.make(other)
        #expect(VaultSession(near: other, memory: (defaults, "a")).box == session.box)
        try FileManager.default.removeItem(at: root)
        #expect(VaultSession(near: other, memory: (defaults, "a")).box != nil)
    }

    @Test func aHiddenPasswordIsDescribedWithoutShowingIt() {
        #expect(VaultSession.describe("sample-Pass 1") == "已输入 13 个字符")
        #expect(VaultSession.describe("pass ").hasSuffix("开头或结尾有空格"))
        #expect(VaultSession.describe("ｐass中").contains("有 2 个不是英文键盘的字符"))
        #expect(!VaultSession.describe("secret中").contains("secret"))
    }
}
