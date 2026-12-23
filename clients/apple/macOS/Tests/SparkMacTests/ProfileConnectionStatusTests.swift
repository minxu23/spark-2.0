import Foundation
import Testing
@testable import SparkMac

@MainActor struct ProfileConnectionStatusTests {
    @Test func checkUpdatesStatusAndProfileSubtitleAcrossRetries() async throws {
        let workspace = try workspace()
        let responses = ResponseSequence([200, 0, 401, 403, 200])
        let link = try link { request in
            try await response(to: request, code: responses.next(), service: "cloud")
        }
        workspace.services = [link]
        #expect(workspace.connectionStatus(for: link) == .configured)
        #expect(ProfileIdentity(link: link).detail(in: workspace).hasPrefix("已配置 · "))

        for (expected, label) in [
            (ServiceConnectionStatus.verified, "已验证"),
            (.offline, "离线"),
            (.authorizationExpired, "授权失效"),
            (.authorizationExpired, "授权失效"),
            (.verified, "已验证"),
        ] {
            await workspace.checkConnection(link)
            #expect(workspace.connectionStatus(for: link) == expected)
            #expect(ProfileIdentity(link: link).detail(in: workspace).hasPrefix(label + " · "))
            #expect(!workspace.isCheckingConnection(link))
        }
    }

    @Test func changedIdentityInvalidatesAuthorization() async throws {
        let workspace = try workspace()
        let link = try link { request in
            try response(to: request, code: 200, service: "cloud", member: "different-member")
        }
        workspace.services = [link]
        await workspace.checkConnection(link)
        #expect(workspace.connectionStatus(for: link) == .authorizationExpired)
    }

    @Test func sameMemberInDifferentServicesHasIndependentStatus() async throws {
        let workspace = try workspace()
        let cloud = try link { request in try response(to: request, code: 401, service: "cloud") }
        let team = try link(service: "team") { request in try response(to: request, code: 200, service: "team") }
        workspace.services = [cloud, team]

        await workspace.checkConnection(team)
        #expect(workspace.connectionStatus(for: team) == .verified)
        #expect(workspace.connectionStatus(for: cloud) == .configured)
        await workspace.checkConnection(cloud)
        #expect(workspace.connectionStatus(for: team) == .verified)
        #expect(workspace.connectionStatus(for: cloud) == .authorizationExpired)

        ProfileIdentity(link: cloud).disconnect(from: workspace)
        #expect(workspace.services.map(\.connectionSession) == [team.connectionSession])
        #expect(workspace.connectionStatus(for: team) == .verified)
    }

    @Test func disconnectClearsResultAndLateCheckCannotAffectReconnection() async throws {
        let workspace = try workspace()
        let responses = ResponseSequence([401, 200])
        let pending = PendingResponse()
        let original = try link { request in
            let code = await responses.next()
            if code == 200 { await pending.wait() }
            return try response(to: request, code: code, service: "cloud")
        }
        workspace.services = [original]
        await workspace.checkConnection(original)
        #expect(workspace.connectionStatus(for: original) == .authorizationExpired)

        let check = Task { await workspace.checkConnection(original) }
        var requests = pending.started.makeAsyncIterator()
        _ = await requests.next()
        #expect(workspace.isCheckingConnection(original))
        #expect(workspace.connectionStatus(for: original) == .authorizationExpired)

        ProfileIdentity(link: original).disconnect(from: workspace)
        let reconnected = try link { request in try response(to: request, code: 0, service: "cloud") }
        workspace.services = [reconnected]
        #expect(workspace.connectionStatus(for: original) == .configured)
        #expect(workspace.connectionStatus(for: reconnected) == .configured)
        #expect(!workspace.isCheckingConnection(reconnected))
        await workspace.checkConnection(reconnected)

        await pending.finish()
        await check.value
        #expect(workspace.connectionStatus(for: original) == .configured)
        #expect(workspace.connectionStatus(for: reconnected) == .offline)
    }

    @Test func cancelledCheckKeepsLastCompletedResult() async throws {
        let workspace = try workspace()
        let responses = ResponseSequence([200, 401])
        let pending = PendingResponse()
        let link = try link { request in
            let code = await responses.next()
            if code == 401 { await pending.wait() }
            return try response(to: request, code: code, service: "cloud")
        }
        workspace.services = [link]
        await workspace.checkConnection(link)
        #expect(workspace.connectionStatus(for: link) == .verified)

        let check = Task { await workspace.checkConnection(link) }
        var requests = pending.started.makeAsyncIterator()
        _ = await requests.next()
        check.cancel()
        await pending.finish()
        await check.value
        #expect(workspace.connectionStatus(for: link) == .verified)
        #expect(!workspace.isCheckingConnection(link))
    }

    private func workspace() throws -> Workspace {
        let defaults = try #require(UserDefaults(suiteName: testSuite("SparkProfileConnectionTests-" + UUID().uuidString)))
        return Workspace(quietDay: false, defaults: defaults)
    }

    private func link(service: String = "cloud", transport: @escaping ServiceConnection.Transport) throws -> ServiceLink {
        let api = try ServiceConnection(address: "https://service.fixture.invalid",
                                        token: String(repeating: "fixture_", count: 4), transport: transport)
        return ServiceLink(api: api, info: .init(version: 1, workspace: "fixture", service: service,
                                                member: "fixture-member", role: "member", paired: false,
                                                episode: false, remaining: 0))
    }
}

private func response(to request: URLRequest, code: Int, service: String, member: String = "fixture-member")
    throws -> (Data, URLResponse) {
    #expect(request.url?.path == "/v1/capabilities")
    if code == 0 { throw URLError(.notConnectedToInternet) }
    let data = try JSONSerialization.data(withJSONObject: [
        "version": 1, "workspace": "fixture", "service": service, "member": member,
        "role": "member", "paired": false, "episode": false, "remaining": 0,
    ])
    let url = try #require(request.url)
    let http = try #require(HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil))
    return (data, http)
}

private actor ResponseSequence {
    private var codes: [Int]

    init(_ codes: [Int]) { self.codes = codes }

    func next() -> Int { codes.removeFirst() }
}

private actor PendingResponse {
    let started: AsyncStream<Void>
    private let signal: AsyncStream<Void>.Continuation
    private var reply: CheckedContinuation<Void, Never>?

    init() {
        (started, signal) = AsyncStream.makeStream()
    }

    func wait() async {
        await withCheckedContinuation { continuation in
            reply = continuation
            signal.yield(())
        }
    }

    func finish() {
        reply?.resume()
        reply = nil
        signal.finish()
    }
}
