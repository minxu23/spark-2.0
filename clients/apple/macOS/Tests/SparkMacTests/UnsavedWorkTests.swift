import AppKit
import Foundation
import Testing
@testable import SparkMac

/// What would be lost by quitting, switching the library, disconnecting, or by another window.
@MainActor struct UnsavedWorkTests {
    private struct Refused: Error {}

    private func library(_ name: String = "甲.md") throws -> LibraryLocation {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("SparkUnsaved-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url.appendingPathComponent("Spark/笔记"), withIntermediateDirectories: true)
        try Data("# 甲\n\n正文。\n".utf8).write(to: url.appendingPathComponent("Spark/笔记/" + name))
        return try LibraryLocation(url)
    }

    private func link(_ service: String = "cloud") throws -> ServiceLink {
        let api = try ServiceConnection(address: "https://fixture.invalid", token: String(repeating: "x", count: 32)) { _ in throw Refused() }
        let info = #"{"version":1,"workspace":"\#(service)","service":"\#(service)","member":"m","role":"member","paired":false,"episode":false,"remaining":0}"#
        return ServiceLink(api: api, info: try JSONDecoder().decode(ServiceConnection.Info.self, from: Data(info.utf8)))
    }

    private func wait(_ done: () -> Bool) async throws {
        for _ in 0..<400 where !done() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(done())
    }

    @Test func quittingAsksOnlyWhenSomethingWouldBeLost() {
        let exit = ServiceExit()
        var asked = [[String]](), quit = 0
        func reply(_ unsent: [String], _ answer: Bool) -> NSApplication.TerminateReply {
            exit.terminationReply(currentJobs: { [] }, research: { [] }, unsent: { unsent }, confirmLoss: { asked.append($0); return answer },
                                  confirmPause: { Issue.record("没有任务时不该询问暂停"); return false }, willQuit: { quit += 1 }, reply: {})
        }
        #expect(reply([], false) == .terminateNow && asked.isEmpty && quit == 1)
        #expect(reply(["1 条草稿"], false) == .terminateCancel && quit == 1)
        #expect(reply(["1 条草稿"], true) == .terminateNow && quit == 2)
        #expect(asked == [["1 条草稿"], ["1 条草稿"]])
    }

    @Test func draftsAreCountedForTheConnectionTheyBelongTo() throws {
        let workspace = Workspace(), cloud = try link(), team = try link("team")
        workspace.services = [cloud, team]
        #expect(workspace.unsent().isEmpty)
        let composer = workspace.publicDrafts.composer(for: cloud)
        composer.annotate(PublicationDraft(kind: .annotation, title: "标题", text: "想法", url: "", anchor: nil))
        #expect(composer.hasDraft)
        #expect(workspace.unsent().count == 1 && workspace.unsent(with: cloud).count == 1 && workspace.unsent(with: team).isEmpty)
    }

    @Test func switchingTheLibraryKeepsDraftsUntilConfirmed() async throws {
        let a = try library(), b = try library()
        let session = LibrarySession(defaults: nil)
        session.inspect(a.folder, expected: a)
        try await wait { session.workspace.local?.location == a }
        let cloud = try link(), old = session.workspace
        old.services = [cloud]
        let composer = old.publicDrafts.composer(for: cloud)
        composer.annotate(PublicationDraft(kind: .annotation, title: "标题", text: "想法", url: "", anchor: nil))
        @MainActor final class Asking { var answer = false, asked = 0 }
        let asking = Asking()
        session.confirmLoss = { _ in asking.asked += 1; return asking.answer }
        session.inspect(b.folder)
        try await wait { if case .confirm = session.phase { true } else { false } }
        session.confirm()
        #expect(asking.asked == 1 && session.workspace === old && composer.hasDraft)
        session.showDemo()
        #expect(asking.asked == 2 && session.workspace === old && composer.hasDraft)
        asking.answer = true
        session.confirm()
        try await wait { session.workspace.local?.location == b }
        #expect(asking.asked == 3 && !composer.hasDraft && old.unsent().isEmpty)
    }

    @Test func closingAWindowAsksAndKeepsItsDelegate() {
        final class Original: NSObject, NSWindowDelegate {
            var resized = 0
            func windowDidResize(_ notification: Notification) { resized += 1 }
        }
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 200, height: 200), styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let original = Original(), closing = WindowCloseGuard()
        window.delegate = original
        closing.install(on: window)
        closing.install(on: window)
        var unsent = [String](), asked = 0, answer = false
        closing.unsent = { unsent }
        closing.confirmLoss = { _ in asked += 1; return answer }
        #expect(window.delegate === closing && closing.windowShouldClose(window) && asked == 0)
        unsent = ["1 条草稿"]
        #expect(!closing.windowShouldClose(window) && asked == 1)
        answer = true
        #expect(closing.windowShouldClose(window) && asked == 2)
        window.delegate?.windowDidResize?(Notification(name: NSWindow.didResizeNotification, object: window))
        #expect(original.resized == 1)
        closing.remove(from: window)
        #expect(window.delegate === original)
    }

    @Test func theNextEditExpectsWhatTheFileHolds() throws {
        let root = try library(), path = "Spark/笔记/乙.md"
        let original = "---\nspark_id: 11111111-2222-3333-4444-555555555555\n---\n# 乙\n\n正文。\n"
        try LibraryWriter.write(root, path: path, text: original)
        // The person removed the header while editing. The file keeps its identity.
        let first = "# 乙\n\n改过一次。\n"
        try LibraryWriter.write(root, path: path, text: first, expected: original)
        let stored = LibraryWriter.stored(first, replacing: original)
        #expect(stored != first)
        #expect(try LibraryWriter.latest(root, path: path) == stored)
        try LibraryWriter.write(root, path: path, text: "# 乙\n\n改过两次。\n", expected: stored)
        #expect(try LibraryWriter.latest(root, path: path).contains("改过两次"))
    }

    @Test func anotherWindowKeepsItsTags() async throws {
        let root = try library(), prefs = try #require(UserDefaults(suiteName: testSuite("SparkUnsaved." + UUID().uuidString)))
        let content = try await LocalLibrary.load(LocalLibrary.scan(root))
        let first = Workspace(local: content, defaults: prefs), second = Workspace(local: content, defaults: prefs)
        let article = try #require(first.articles.first)
        first.applyOrganization([article.id], action: "星标", tag: "")
        let stale = Workspace(local: content, defaults: prefs)
        second.applyOrganization([article.id], action: "加标签", tag: "重点")
        stale.toggleFlag(article, star: true)
        #expect(try #require(second.jobs).latestOrganization().entries[article.id]?.tags == ["重点"])
    }

    @Test func whatCannotBeReadIsKeptAside() async throws {
        let root = try library(), prefs = try #require(UserDefaults(suiteName: testSuite("SparkUnsaved." + UUID().uuidString)))
        let content = try await LocalLibrary.load(LocalLibrary.scan(root))
        let key = "spark2.subscriptions." + LibraryWriter.hash(root.storageID), newer = Data(#"{"version":9}"#.utf8)
        prefs.set(newer, forKey: key + ".organization")
        let workspace = Workspace(local: content, defaults: prefs)
        let article = try #require(workspace.articles.first)
        workspace.applyOrganization([article.id], action: "折叠", tag: "")
        #expect(prefs.data(forKey: key + ".organization") != newer)
        #expect(prefs.data(forKey: key + ".organization.unreadable") == newer)
        // A later problem does not replace the first copy.
        prefs.set(Data("x".utf8), forKey: key + ".organization")
        _ = Workspace(local: content, defaults: prefs)
        #expect(prefs.data(forKey: key + ".organization.unreadable") == newer)
    }

    @Test func typedMarksAreKeptWhenThePageCloses() {
        let saved = PersonalFields(starred: false, remark: "旧备注", tags: ["甲"])
        var draft = saved
        #expect(PersonalSheet.unsaved(draft, since: saved).isEmpty)
        draft.starred = true
        #expect(PersonalSheet.unsaved(draft, since: saved).isEmpty)
        draft.remark = "新备注"
        draft.tags = ["甲", "乙", " "]
        #expect(PersonalSheet.unsaved(draft, since: saved) == "新备注\n标签：甲、乙")
    }
}
