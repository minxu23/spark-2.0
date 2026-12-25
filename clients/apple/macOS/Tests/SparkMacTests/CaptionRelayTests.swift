import Foundation
import Testing
@testable import SparkMac

/// Answers like the service and keeps what it was asked.
private actor Script {
    typealias Answer = (code: Int, body: String)
    private var answers: [String: [Answer]]
    private(set) var asked = [(op: String, body: [String: Any])]()

    init(_ answers: [String: [Answer]]) { self.answers = answers }

    func answer(_ request: URLRequest) throws -> (Data, URLResponse) {
        let op = request.url!.lastPathComponent
        asked.append((op, try JSONSerialization.jsonObject(with: request.httpBody ?? Data("{}".utf8)) as? [String: Any] ?? [:]))
        var rest = answers[op] ?? []
        // The last answer of an operation stays.
        let next = rest.count > 1 ? rest.removeFirst() : rest.first ?? (200, "{}")
        answers[op] = rest
        if next.code == 0 { throw URLError(.notConnectedToInternet) }
        return (Data(next.body.utf8), HTTPURLResponse(url: request.url!, statusCode: next.code, httpVersion: nil, headerFields: nil)!)
    }

    func operations() -> [String] { asked.map(\.op) }
    func text(_ op: String, _ key: String) -> [String] { asked.filter { $0.op == op }.map { "\($0.body[key] ?? "-")" } }
}

private actor Pauses {
    private(set) var seconds = [Int]()
    func add(_ value: Duration) { seconds.append(Int(value.components.seconds)) }
}

private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var passed = 0
    var minutes: Int { lock.withLock { passed } }
    func advance() { lock.withLock { passed += 1 } }
}

struct CaptionRelayTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("spark-relay-test-" + UUID().uuidString)
    private var store: CaptionRelayStore { .init(folder: folder) }
    private static let revoked = (403, #"{"error":"access_denied"}"#)
    private static let task = (200, #"{"id":"lease","video":"abcdefghijk","want":"captions","titles":true}"#)
    private static let sound = (200, #"{"id":"lease","video":"abcdefghijk","want":"audio","titles":true}"#)
    private static let accepted = (200, #"{"accepted":true}"#)

    private func relay(_ script: Script, pauses: Pauses = .init(),
                       prepare: @escaping @Sendable (Bool) async throws -> Void = { _ in },
                       fetch: @escaping CaptionRelay.Fetch = { _, _, _ in .captions(Data("WEBVTT".utf8), format: "vtt", duration: 9, title: "节目") }) throws -> CaptionRelay {
        let api = try ServiceConnection(address: "https://cloud.invalid", token: String(repeating: "k", count: 43)) { try await script.answer($0) }
        return CaptionRelay(api: api, store: store, prepare: prepare, fetch: fetch, sleep: { await pauses.add($0) })
    }

    @Test func fetchesAndBringsBackUntilItsKeyIsWithdrawn() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = Script(["relay_claim": [(200, "{}"), Self.task, Self.revoked], "relay_submit": [Self.accepted]])
        let pauses = Pauses()
        let store = store
        let ending = try await relay(script, pauses: pauses, fetch: { task, _, named in
            #expect(store.status?.phase == .fetching && store.status?.video == task.video)
            named("正在取的节目")
            #expect(store.status?.title == "正在取的节目")
            return .captions(Data("WEBVTT".utf8), format: "vtt", duration: 9, title: "节目")
        }).run()
        #expect(ending == .revoked)
        #expect(await script.operations() == ["relay_claim", "relay_claim", "relay_submit", "relay_claim"])
        #expect(await script.text("relay_submit", "captions") == [Data("WEBVTT".utf8).base64EncodedString()])
        #expect(await script.text("relay_submit", "title") == ["节目"])
        #expect(await pauses.seconds == [60])
        #expect(store.status?.phase == .revoked && store.status?.delivered == "节目" && store.status?.contact != nil)
    }

    @Test func olderServiceGetsNoTitle() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = Script(["relay_claim": [(200, #"{"id":"lease","video":"abcdefghijk","want":"captions"}"#), Self.revoked], "relay_submit": [Self.accepted]])
        _ = try await relay(script).run()
        #expect(await script.text("relay_submit", "title") == ["-"])
    }

    @Test func refusalIsReportedAndShown() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = Script(["relay_claim": [Self.task, Self.revoked], "relay_submit": [Self.accepted]])
        _ = try await relay(script, fetch: { _, _, _ in throw YouTubeCaptions.failure("读取字幕列表", "Sign in to confirm you're not a bot") }).run()
        #expect(await script.text("relay_submit", "error") == ["youtube_access"])
        #expect(await script.text("relay_submit", "refused") == ["1"])
        #expect(store.status?.refusedAt != nil && store.status?.delivered == nil)
    }

    @Test func reasonsAreThoseOfTheService() {
        func code(_ error: any Error) -> String { let (reason, refused) = CaptionRelay.reason(error); return reason + (refused ? "!" : "") }
        #expect(code(YouTubeCaptions.NoTracks()) == "no_captions")
        #expect(code(CaptionRelay.Finding(reason: "captions_appeared")) == "captions_appeared")
        #expect(code(YouTubeCaptions.failure("", "Sign in to confirm your age. This video may be inappropriate")) == "youtube_access")
        #expect(code(YouTubeCaptions.failure("", "HTTP Error 429")) == "youtube_limited!")
        #expect(code(YouTubeCaptions.failure("", "Private video. Sign in")) == "youtube_access")
        #expect(code(YouTubeCaptions.failure("", "Unable to download webpage")) == "unavailable")
        #expect(code(YouTubeCaptions.failure("", "Something new")) == "stage_failed")
        // Faults of this Mac say nothing about the video.
        #expect(code(CocoaError(.fileWriteOutOfSpace)) == "unavailable")
    }

    @Test func aLostTaskIsLeftAlone() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = Script(["relay_claim": [Self.task, Self.revoked], "relay_submit": [(409, #"{"error":"lease_lost"}"#)]])
        let pauses = Pauses()
        #expect(try await relay(script, pauses: pauses).run() == .revoked)
        #expect(await script.operations() == ["relay_claim", "relay_submit", "relay_claim"])
        #expect(await pauses.seconds == [5])
        #expect(store.status?.delivered == nil)
    }

    @Test func soundIsSentInOrderAndASingleFailureIsRepeated() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = Script(["relay_claim": [Self.sound, Self.revoked], "relay_audio": [Self.accepted, (0, ""), Self.accepted]])
        let pauses = Pauses()
        _ = try await relay(script, pauses: pauses, fetch: { _, folder, _ in
            let file = folder.appendingPathComponent("audio.webm")
            try Data(repeating: 7, count: CaptionRelay.part + 3).write(to: file)
            return .audio(file, duration: 60, title: "")
        }).run()
        #expect(await script.text("relay_audio", "offset") == ["0", "\(CaptionRelay.part)", "\(CaptionRelay.part)"])
        #expect(await script.text("relay_audio", "last") == ["0", "1", "1"])
        #expect(await pauses.seconds == [5])
        #expect(store.status?.delivered == "abcdefghijk")
    }

    @Test func offlineWaitsLongerEachTimeAndOnlyTheServiceCanWithdraw() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        // A sign-in page of a hotel also answers 403.
        let script = Script(["relay_claim": [(0, ""), (403, "<html>"), (502, ""), (0, ""), (0, ""), (0, ""), (200, "{}"), (0, ""), Self.revoked]])
        let pauses = Pauses()
        #expect(try await relay(script, pauses: pauses).run() == .revoked)
        #expect(await pauses.seconds == [60, 120, 240, 480, 600, 600, 60, 60])
    }

    @Test func noWorkIsTakenWithoutThePrograms() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = Script(["relay_claim": [Self.revoked]])
        let pauses = Pauses()
        let attempts = Script(["relay_claim": []])
        #expect(try await relay(script, pauses: pauses, prepare: { _ in
            _ = try await attempts.answer(URLRequest(url: URL(string: "https://x.invalid/prepare")!))
            if await attempts.operations().count <= 2 { throw URLError(.notConnectedToInternet) }
        }).run() == .revoked)
        #expect(await pauses.seconds == [60])
        #expect(await script.operations() == ["relay_claim"])
    }

    @Test func aFileThatTheServiceDoesNotAcceptIsGivenBack() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = Script(["relay_claim": [Self.task, Self.revoked], "relay_submit": [(507, #"{"error":"storage_full"}"#), Self.accepted]])
        let pauses = Pauses()
        _ = try await relay(script, pauses: pauses).run()
        #expect(await script.text("relay_submit", "error") == ["-", "unavailable"])
        #expect(await pauses.seconds.isEmpty)
        #expect(store.status?.delivered == nil)
    }

    @Test func aTaskIsGivenBackWhenTheProcessMustEnd() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = Script(["relay_claim": [Self.sound], "relay_submit": [Self.accepted]])
        let (begun, signal) = AsyncStream.makeStream(of: Void.self)
        let worker = try relay(script, fetch: { _, _, _ in
            signal.finish()
            try await Task.sleep(for: .seconds(60))
            throw CancellationError()
        })
        let work = Task { await worker.run() }
        for await _ in begun {}
        work.cancel()
        #expect(await work.value == .stopped)
        #expect(await script.operations() == ["relay_claim", "relay_submit"])
        #expect(await script.text("relay_submit", "error") == ["unavailable"])
    }

    @Test func aFailedUpdateIsTriedAgainInAnHour() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = Script(["relay_claim": Array(repeating: (200, "{}"), count: 62) + [Self.revoked]])
        let updates = Pauses(), clock = Clock()
        var worker = try relay(script, prepare: { update in
            guard update else { return }
            await updates.add(.seconds(clock.minutes))
            if clock.minutes == 0 { throw URLError(.notConnectedToInternet) }
        })
        worker.sleep = { _ in clock.advance() }
        worker.now = { Date(timeIntervalSince1970: Double(clock.minutes) * 60) }
        _ = await worker.run()
        #expect(await updates.seconds == [0, 60])
    }

    @Test func aNewerSparkTakesOver() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = Script([:])
        var worker = try relay(script)
        worker.isOutdated = { true }
        #expect(await worker.run() == .replaced)
        #expect(await script.operations().isEmpty)
    }

    // MARK: The switch

    private func link(_ script: Script) throws -> ServiceLink {
        let api = try ServiceConnection(address: "https://cloud.invalid", token: String(repeating: "m", count: 43)) { try await script.answer($0) }
        let info = try JSONDecoder().decode(ServiceConnection.Info.self, from: Data(#"{"version":1,"workspace":"w","service":"cloud","member":"m","role":"owner","paired":false,"episode":true,"remaining":1,"memberModels":true}"#.utf8))
        #expect(info.canUseRelays)
        return ServiceLink(api: api, info: info)
    }

    @Test @MainActor func switchAddsAndWithdrawsTheKey() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = Script(["relay_add": [(200, #"{"id":"r1","key":"relay-secret"}"#)]])
        let link = try link(script)
        var running = false
        try await CaptionRelayAgent.enable(link, label: "书房", store: store) { running = true }
        #expect(running && store.settings == .init(id: "r1", key: "relay-secret", address: "https://cloud.invalid", workspace: "w", member: "m"))
        let rights = try FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent("settings.json").path)[.posixPermissions] as? Int
        #expect(rights == 0o600)
        #expect(try await CaptionRelayAgent.disable(link, store: store) { running = false })
        #expect(!running && store.settings == nil)
        #expect(await script.operations() == ["relay_add", "relay_remove"])
        #expect(await script.text("relay_remove", "id") == ["r1"])
    }

    @Test @MainActor func failedStartLeavesNoKeyBehind() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = Script(["relay_add": [(200, #"{"id":"r1","key":"relay-secret"}"#)]])
        let link = try link(script)
        await #expect(throws: CocoaError.self) {
            try await CaptionRelayAgent.enable(link, label: "书房", store: store) { throw CocoaError(.fileWriteUnknown) }
        }
        #expect(store.settings == nil)
        #expect(await script.operations() == ["relay_add", "relay_remove"])
    }

    @Test @MainActor func switchedOffWithoutConnectionSaysThatTheKeyRemains() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let settings = CaptionRelayStore.Settings(id: "r1", key: "k", address: "https://cloud.invalid", workspace: "w", member: "m")
        try store.save(settings)
        #expect(try await !CaptionRelayAgent.disable(nil, store: store) {})
        #expect(store.settings == nil)
        try store.save(settings)
        let gone = Script(["relay_remove": [(404, #"{"error":"unknown_relay"}"#)]])
        #expect(try await CaptionRelayAgent.disable(link(gone), store: store) {})
    }

    // MARK: The programs

    @Test func sumsAreReadByName() {
        let sum = String(repeating: "a", count: 64)
        let list = "\(String(repeating: "b", count: 64))  yt-dlp_macos\n\(sum)  yt-dlp_macos.zip\nshort  deno.zip\n"
        #expect(CaptionRelayTools.sum(of: "yt-dlp_macos.zip", in: list) == sum)
        #expect(CaptionRelayTools.sum(of: "deno.zip", in: list) == nil)
        #expect(CaptionRelayTools.sum(of: "yt-dlp", in: list) == nil)
    }

    /// A publisher with programs that only print a version.
    private func publisher(_ version: String, broken: Bool = false, falseSum: Bool = false) throws -> CaptionRelayTools.Download {
        let work = folder.appendingPathComponent("publisher-" + version, isDirectory: true)
        var files = [String: URL]()
        var sums = ""
        for (file, program) in [(CaptionRelayTools.denoFile, "deno"), (CaptionRelayTools.ytdlpFile, "yt-dlp_macos")] {
            let content = work.appendingPathComponent(program + "-content", isDirectory: true)
            try FileManager.default.createDirectory(at: content, withIntermediateDirectories: true)
            let script = content.appendingPathComponent(program)
            try Data("#!/bin/sh\necho \(version)\nexit \(broken ? 1 : 0)\n".utf8).write(to: script)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
            let archive = work.appendingPathComponent(file)
            let zip = Process()
            zip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            zip.arguments = ["-c", "-k", content.path, archive.path]
            try zip.run()
            zip.waitUntilExit()
            files[file] = archive
            sums += (falseSum ? String(repeating: "0", count: 64) : try CaptionRelayTools.digest(archive)) + "  " + file + "\n"
        }
        let list = work.appendingPathComponent("sums")
        try Data(sums.utf8).write(to: list)
        let published = files
        return { source, target in
            #expect(source.scheme == "https" && source.host == "github.com")
            try FileManager.default.copyItem(at: published[source.lastPathComponent] ?? list, to: target)
        }
    }

    @Test func programsAreCheckedAndOnlyAGoodUpdateReplacesThem() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        var tools = CaptionRelayTools(folder: folder.appendingPathComponent("tools"))
        func installed() throws -> String { try String(contentsOfFile: tools.program, encoding: .utf8) }
        tools.download = try publisher("1", falseSum: true)
        await #expect(throws: LibraryWriter.Failure.self) { try await tools.prepare(update: true) }
        #expect(!tools.areInstalled)
        tools.download = try publisher("2")
        try await tools.prepare(update: false)
        #expect(tools.areInstalled)
        #expect(try installed().contains("echo 2"))
        tools.download = try publisher("3", broken: true)
        try await tools.prepare(update: false)
        await #expect(throws: LibraryWriter.Failure.self) { try await tools.prepare(update: true) }
        #expect(tools.areInstalled)
        #expect(try installed().contains("echo 2"))
        tools.download = try publisher("4")
        try await tools.prepare(update: true)
        #expect(try installed().contains("echo 4"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: tools.folder.path).sorted() == ["deno", "yt-dlp", "yt-dlp.sha256"])
    }

    /// The system itself ends the app when it reads this away from the main thread.
    @Test func deeplyNestedAnswersAreOnlyUnreadable() async {
        for depth in [600, 200_000] {
            let nested = String(repeating: "{\"a\":", count: depth) + "1" + String(repeating: "}", count: depth)
            let deep = Data(("{\"subtitles\":{},\"automatic_captions\":" + nested + "}").utf8)
            await Task.detached {
                #expect(throws: LibraryWriter.Failure.self) { try YouTubeCaptions.select(deep) }
                #expect(YouTubeCaptions.duration(deep) == nil)
            }.value
        }
    }

    @Test func stateIsTold() {
        #expect(CaptionRelayPanel.line(nil) == "正在启动…")
        #expect(CaptionRelayPanel.line(.init(phase: .fetching, video: "abcdefghijk")) == "正在取字幕：abcdefghijk")
        #expect(CaptionRelayPanel.line(.init(phase: .fetching, title: "节目", audio: true)) == "正在取音频：节目")
        #expect(CaptionRelayPanel.line(.init(phase: .waiting, process: 0)).hasPrefix("没有在运行"))
    }

    @Test func titleIsOneLine() {
        #expect(CaptionRelay.title(Data(#"{"title":" 第一行\n 第二行 "}"#.utf8)) == "第一行 第二行")
        #expect(CaptionRelay.title(Data(#"{"title":null}"#.utf8)) == "")
    }

    @Test @MainActor func jobNamesAPathAndEachCopyHasItsOwn() throws {
        let values = CaptionRelayAgent.configuration(label: "a.caption-relay", executable: "/x/Spark 2.0.app/Contents/MacOS/SparkMac", bundle: "a")
        #expect(PropertyListSerialization.propertyList(values, isValidFor: .xml))
        #expect(values["Program"] as? String == "/x/Spark 2.0.app/Contents/MacOS/SparkMac")
        // tools/package-baseline.sh takes a command line that starts with the path for an open window.
        #expect(values["ProgramArguments"] as? [String] == ["SparkMac", CaptionRelayAgent.argument])
        #expect(values["KeepAlive"] as? [String: Bool] == ["SuccessfulExit": false])
    }
}
