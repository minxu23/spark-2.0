import Foundation
import SparkCore
import Testing
@testable import SparkMobile

@MainActor @Suite struct MobileSessionTests {
    @Test func openingALinkContactsNobodyUntilConfirmed() async {
        let service = FakeService()
        let session = makeSession(service)
        session.open(FakeService.link())
        guard case .confirm(let link) = session.pairing else { Issue.record("no confirmation"); return }
        #expect(link.service == .team)
        try? await Task.sleep(for: .milliseconds(40))
        #expect(await service.operations.isEmpty)
        session.cancelPairing()
        #expect(session.pairing == nil)
        #expect(await service.operations.isEmpty)
    }

    @Test func nothingIsReadableBeforeThePageAllowsIt() async {
        let service = FakeService(), store = MemoryStore()
        let session = makeSession(service, store: store)
        session.open(FakeService.link())
        session.confirmPairing(label: "  ", remember: true)
        #expect(await until { if case .waiting(let status) = session.pairing { status.digits == "4821" } else { false } })
        #expect(session.connection == nil && store.load() != nil)
        // Another link must not throw the waiting one away.
        session.open(FakeService.link(host: "other.local"))
        guard case .waiting = session.pairing else { Issue.record("lost the waiting request"); return }
        #expect(await !service.operations.contains("capabilities"))
        await service.set { $0.state = "allowed" }
        #expect(await until { session.connection != nil })
        #expect(session.pairing == nil && session.remembers && session.notice == nil)
        let label = await service.calls.first.flatMap { try? JSONSerialization.jsonObject(with: $0.body) as? [String: Any] }
        #expect(label?["label"] as? String == "手机")
    }

    @Test(arguments: ["denied", "revoked", "expired"])
    func refusalsLeaveNothingBehind(kind: String) async {
        let service = FakeService(), store = MemoryStore()
        let session = makeSession(service, store: store)
        session.open(FakeService.link())
        session.confirmPairing(label: "合成手机", remember: true)
        _ = await until { if case .waiting = session.pairing { true } else { false } }
        await service.set {
            if kind == "denied" { $0.state = "denied" } else { $0.revoked = $0.known }
        }
        #expect(await until { if case .failed = session.pairing { true } else { false } })
        guard case .failed(let message) = session.pairing else { return }
        #expect(message.contains(kind == "denied" ? "被拒绝" : "已失效"))
        #expect(store.load() == nil && session.connection == nil && !session.remembers)
    }

    @Test(arguments: [("pairing_used", "已被使用"), ("invalid_pairing", "已过期")])
    func usedAndExpiredCodesReadDifferently(reason: String, words: String) async {
        let service = FakeService()
        await service.set { $0.statusError = (403, reason) }
        let session = makeSession(service)
        session.open(FakeService.link())
        session.confirmPairing(label: "合成手机", remember: false)
        #expect(await until { if case .failed(let text) = session.pairing { text.contains(words) } else { false } })
    }

    @Test func lostReplyIsRetriedWithTheSameCredential() async {
        let service = FakeService()
        await service.set { $0.loseRedeem = true }
        let session = makeSession(service)
        session.open(FakeService.link())
        session.confirmPairing(label: "合成手机", remember: false)
        #expect(await until { if case .uncertain = session.pairing { true } else { false } })
        await service.set { $0.down = false }
        session.confirmPairing(label: "合成手机", remember: false)
        #expect(await until { if case .waiting = session.pairing { true } else { false } })
        #expect(await service.known.count == 1)
    }

    @Test func cancellingWithdrawsTheRequest() async {
        let service = FakeService(), store = MemoryStore()
        let session = makeSession(service, store: store)
        session.open(FakeService.link())
        session.confirmPairing(label: "合成手机", remember: true)
        _ = await until { if case .waiting = session.pairing { true } else { false } }
        session.cancelPairing()
        #expect(session.pairing == nil && store.load() == nil)
        #expect(await until { await service.revoked == service.known })
    }

    @Test func cancellingBeforeTheReplyWithdrawsToo() async {
        let service = FakeService()
        await service.set { $0.slowRedeem = true }
        let session = makeSession(service)
        session.open(FakeService.link())
        session.confirmPairing(label: "合成手机", remember: false)
        _ = await until { await !service.known.isEmpty }
        session.cancelPairing()
        #expect(await until { await service.revoked == service.known })
    }

    @Test func anAnswerGivenWhileThePhoneWasLockedCounts() async {
        let service = FakeService()
        await service.set { $0.wait = -60 }
        let session = makeSession(service)
        session.open(FakeService.link())
        session.confirmPairing(label: "合成手机", remember: false)
        _ = await until { if case .waiting = session.pairing { true } else { false } }
        await service.set { $0.state = "allowed" }
        #expect(await until { session.connection != nil })

        let late = makeSession(service)
        await service.set { $0.state = "waiting" }
        late.open(FakeService.link())
        late.confirmPairing(label: "合成手机", remember: false)
        _ = await until { if case .waiting = late.pairing { true } else { false } }
        await service.set { $0.revoked = $0.known }
        #expect(await until { if case .failed(let text) = late.pairing { text.contains("超过五分钟") } else { false } })
    }

    @Test func aFailedPairingGoesBackToTheSavedDevice() async {
        let service = FakeService(), store = MemoryStore()
        _ = await connect(service, store: store, remember: true)
        let saved = store.load()
        await service.set { $0.down = true }
        let session = makeSession(service, store: store)
        session.restore()
        _ = await until { session.restoreProblem != nil }
        await service.set { $0.down = false; $0.statusError = (403, "invalid_pairing") }
        session.open(FakeService.link())
        session.confirmPairing(label: "合成手机", remember: true)
        #expect(await until { session.connection != nil && !session.restoring })
        #expect(store.load() == saved)
    }

    @Test func closingTheAppDuringAPairingKeepsTheEarlierDevice() async {
        let service = FakeService(), store = MemoryStore()
        let first = await connect(service, store: store, remember: true)
        let saved = store.load()!
        await service.set { $0.state = "waiting" }
        first.open(FakeService.link())
        first.confirmPairing(label: "合成手机", remember: true)
        _ = await until { if case .waiting = first.pairing { true } else { false } }
        let kept = store.load()!
        #expect(kept.token != saved.token)
        // The app ends here. The new request is refused before it starts again.
        await service.set { $0.state = "allowed"; $0.revoked = [kept.token] }
        let again = MemoryStore(kept), session = makeSession(service, store: again)
        session.restore()
        #expect(await until { session.connection != nil })
        #expect(again.load() == saved && session.connection?.token == saved.token)
    }

    @Test func aRefusalAfterARestartRestoresTheEarlierDevice() async {
        let service = FakeService(), store = MemoryStore()
        _ = await connect(service, store: store, remember: true)
        let saved = store.load()!
        let next = String(repeating: "n", count: 43)
        await service.set { $0.known.insert(next); $0.waitingOnly = next }
        store.save(SavedDevice(service: saved.service, route: saved.route, token: next, earlier: saved))
        let session = makeSession(service, store: store)
        session.restore()
        #expect(await until { if case .waiting = session.pairing { true } else { false } })
        await service.set { $0.revoked = [next]; $0.down = true }
        try? await Task.sleep(for: .milliseconds(30))
        await service.set { $0.down = false }
        #expect(await until { session.connection?.token == saved.token })
        #expect(store.load() == saved)
    }

    @Test(arguments: ["account_pending", "account_frozen"]) func aClosedAccountEndsTheSession(reason: String) async {
        let service = FakeService()
        await service.set { $0.shelfPages["|"] = ["items": [], "next": NSNull()] }
        let session = await connect(service)
        // As the service does it: reading names the reason, and the credential itself is refused.
        await service.set { $0.closed = reason }
        await session.connection?.shelf.reload()
        #expect(session.connection == nil && session.notice != nil)
    }

    @Test func aNewPairingReplacesTheOldOneOnlyWhenAllowed() async {
        let service = FakeService(), store = MemoryStore()
        let session = await connect(service, store: store, remember: true)
        let first = session.connection, saved = store.load()
        await service.set { $0.state = "waiting" }
        session.open(FakeService.link())
        session.confirmPairing(label: "合成手机", remember: true)
        _ = await until { if case .waiting = session.pairing { true } else { false } }
        session.cancelPairing()
        #expect(session.connection === first && store.load() == saved && session.remembers)

        await service.set { $0.state = "allowed" }
        session.open(FakeService.link())
        session.confirmPairing(label: "合成手机", remember: true)
        #expect(await until { session.connection !== first })
        #expect(await until { await service.revoked.contains(saved!.token) })
        #expect(store.load()?.token != saved?.token && session.connection != nil)
    }

    @Test func restartRestoresOnlyWhatWasKept() async {
        let service = FakeService(), store = MemoryStore()
        _ = await connect(service, store: store, remember: false)
        #expect(store.load() == nil)
        _ = await connect(service, store: store, remember: true)
        #expect(store.load() != nil)

        await service.set { $0.down = true }
        let session = makeSession(service, store: store)
        session.restore()
        #expect(await until { session.restoreProblem != nil })
        #expect(store.load() != nil)
        await service.set { $0.down = false }
        session.restore()
        #expect(await until { session.connection != nil && !session.restoring })

        await service.set { $0.revoked = $0.known }
        let last = makeSession(service, store: store)
        last.restore()
        #expect(await until { last.notice != nil })
        #expect(last.connection == nil && store.load() == nil)
    }

    @Test func aLinkOpenedDuringTheRestoreStaysOpen() async {
        let service = FakeService(), store = MemoryStore()
        _ = await connect(service, store: store, remember: true)
        let session = makeSession(service, store: store)
        session.restore()
        session.open(FakeService.link())
        #expect(await until { session.connection != nil })
        guard case .confirm = session.pairing else { Issue.record("lost the link"); return }
        session.cancelPairing()
        #expect(session.connection != nil && store.load() != nil)
    }

    @Test func keychainFailureKeepsTheSession() async {
        let service = FakeService()
        let session = await connect(service, store: MemoryStore(works: false), remember: true)
        #expect(session.connection != nil && !session.remembers && session.notice != nil)
        session.setRemember(true)
        #expect(!session.remembers)
    }

    @Test func revokedDeviceLosesEverythingItShowed() async throws {
        let service = FakeService(), store = MemoryStore()
        await service.set { $0.shelfPages["|"] = ["items": [["kind": "doc", "id": "a", "title": "甲", "rev": 1, "updated": 9]], "next": NSNull()] }
        let session = await connect(service, store: store, remember: true)
        let connection = try #require(session.connection)
        await connection.shelf.reload()
        let page = connection.page(connection.shelf.items[0])
        await service.set { $0.revoked = $0.known }
        await page.open()
        #expect(session.connection == nil && store.load() == nil && session.notice != nil)
        #expect(connection.pages.isEmpty)
        // A late answer has nowhere to go.
        await connection.shelf.reload()
        #expect(session.connection == nil)
    }

    @Test func comingBackAfterRevocationEndsTheConnection() async {
        let service = FakeService()
        let session = await connect(service)
        await session.recheck()
        await service.set { $0.down = true }
        await session.recheck()
        #expect(session.connection != nil)
        await service.set { $0.down = false; $0.revoked = $0.known }
        await session.recheck()
        #expect(session.connection == nil && session.notice != nil)
    }

    @Test func oneMissingItemDoesNotEndTheConnection() async throws {
        let service = FakeService()
        let session = await connect(service)
        let connection = try #require(session.connection)
        let page = connection.page(ShelfItem.sample("gone"))
        await page.open()
        #expect(page.problem?.contains("找不到") == true && session.connection === connection)
    }

    @Test func disconnectingTellsTheService() async {
        let service = FakeService(), store = MemoryStore()
        let session = await connect(service, store: store, remember: true)
        await session.disconnect()
        #expect(session.connection == nil && store.load() == nil && session.notice == nil)
        #expect(await service.revoked == service.known)
        let offline = await connect(service, store: store, remember: true)
        await service.set { $0.down = true }
        await offline.disconnect()
        #expect(offline.connection == nil && store.load() == nil && offline.notice?.contains("设备列表") == true)
    }

    @Test func anAnswerFromInBetweenEndsNothing() async throws {
        let service = FakeService(), store = MemoryStore(), first = await connect(service, store: store, remember: true)
        #expect(first.connection != nil)
        await service.set { $0.refusals["pair_status"] = (401, "gateway") }
        let session = makeSession(service, store: store)
        session.restore()
        #expect(await until { !session.restoring })
        #expect(store.load() != nil && session.restoreProblem != nil)
        await first.check(ReadingProblem.refused(status: 401, reason: nil), from: try #require(first.connection))
        #expect(first.connection != nil)
    }

    @Test func aBusyServiceDoesNotEndAnAllowedPairing() async throws {
        let service = FakeService(), session = makeSession(service)
        await service.set { $0.state = "allowed"; $0.refusals["capabilities"] = (500, "busy") }
        session.open(FakeService.link())
        session.confirmPairing(label: "合成手机", remember: false)
        #expect(await until { await service.operations.filter { $0 == "capabilities" }.count > 2 })
        await service.set { $0.refusals = [:] }
        #expect(await until { session.connection != nil })
        #expect(await !service.operations.contains("pair_leave"))
    }

    @Test func disconnectingDuringARecheckStaysDisconnected() async throws {
        let service = FakeService(), store = MemoryStore(), session = await connect(service, store: store, remember: true), old = try #require(session.connection)
        old.unconfirmed = true
        await service.set { $0.abilities["role"] = "reader"; $0.slow = ["capabilities"] }
        let asked = await service.operations.filter { $0 == "capabilities" }.count
        let check = Task { await session.recheck() }
        #expect(await until { await service.operations.filter { $0 == "capabilities" }.count == asked + 2 })
        await session.disconnect()
        await check.value
        #expect(session.connection == nil && store.load() == nil)
    }

    @Test func aRecheckDoesNotKeepACredentialThatThePersonGaveUp() async throws {
        let service = FakeService(), store = MemoryStore(), session = await connect(service, store: store, remember: true)
        session.connection?.unconfirmed = true
        session.setRemember(false)
        await service.set { $0.abilities["role"] = "reader" }
        await session.recheck()
        #expect(session.connection?.unconfirmed == false && store.load() == nil && !session.remembers)
    }

    @Test func anEarlierServiceThatDoesNotAnswerIsMentioned() async throws {
        let old = FakeService(), new = FakeService(), store = MemoryStore()
        let session = MobileSession(store: store, send: { request, certificate, limits in
            try await (request.url?.host() == "new.local" ? new : old).send(request, certificate, limits)
        }, pause: { _ in try await Task.sleep(for: .milliseconds(5)) })
        await old.set { $0.state = "allowed" }
        await new.set { $0.state = "allowed" }
        session.open(FakeService.link())
        session.confirmPairing(label: "合成手机", remember: true)
        #expect(await until { session.connection != nil })
        await old.set { $0.down = true }
        session.open(FakeService.link(host: "new.local"))
        session.confirmPairing(label: "合成手机", remember: true)
        #expect(await until { session.connection?.route.addresses.first?.host() == "new.local" })
        #expect(await until { session.notice?.contains("没有答复") == true })
    }

    @Test func givingUpAlsoEndsTheDeviceThatWasToBeReplaced() async throws {
        let service = FakeService(), route = try PairingLink(FakeService.link()).route
        await service.set { $0.known = ["old", "new"] }
        let store = MemoryStore(SavedDevice(service: .team, route: route, token: "new", earlier: SavedDevice(service: .team, route: route, token: "old")))
        await makeSession(service, store: store).disconnect()
        #expect(await service.revoked == ["old", "new"] && store.load() == nil)
    }

    @Test func aUsedCodeIsNotReportedAsUnreachable() async throws {
        let service = FakeService()
        let session = MobileSession(store: MemoryStore(), send: { request, certificate, limits in
            if request.url?.lastPathComponent == "pair_status" { throw ReadingProblem.unreachable }
            return try await service.send(request, certificate, limits)
        }, pause: { _ in try await Task.sleep(for: .milliseconds(5)) })
        session.open(FakeService.link())
        session.confirmPairing(label: "合成手机", remember: false)
        #expect(await until { if case .uncertain = session.pairing { true } else { false } })
    }

    @Test func aSecondLinkDoesNotReplaceTheOneOnTheScreen() throws {
        let session = makeSession(FakeService())
        session.open(FakeService.link())
        let shown = session.pairing
        session.open(FakeService.link(host: "attacker.local"))
        #expect(session.pairing == shown)
    }

    @Test func aSavedDeviceOfAnEarlierVersionIsStillRead() throws {
        let old = #"{"service":"team","route":{"addresses":["https://a.local:18763"],"certificate":"\#(FakeService.certificate)"},"token":"t"}"#
        let device = try JSONDecoder().decode(SavedDevice.self, from: Data(old.utf8))
        #expect(device.route.place == FakeService.certificate)
        #expect(try ServiceRoute(addresses: [URL(string: "https://Cloud.example")!]).place == "cloud.example:443")
    }

    @Test func manualEntryNeedsHTTPSAndAWholeCode() {
        let session = makeSession(FakeService())
        session.open(service: .cloud, address: "http://cloud.example.com", code: FakeService.code)
        guard case .failed = session.pairing else { Issue.record("accepted http"); return }
        session.open(service: .cloud, address: " https://cloud.example.com ", code: FakeService.code + "\n")
        guard case .confirm(let link) = session.pairing else { Issue.record("refused a good address"); return }
        #expect(link.route.certificate == nil)
    }
}

extension ShelfItem {
    static func sample(_ id: String, kind: String = "doc") -> ShelfItem {
        let json = ["kind": kind, "id": id, "title": id, "rev": 1, "updated": 1] as [String: Any]
        return try! JSONDecoder().decode(ShelfItem.self, from: JSONSerialization.data(withJSONObject: json))
    }
}
