import Foundation
import Testing
import SparkCore
@testable import SparkMac
@testable import SparkMobile

// Run only in the temporary copy made by the USB smoke test.
@MainActor struct USBCableLive {
    @Test func isolatedLibrary() async throws {
        let root = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["SPARK_USB_FIXTURE"]))
        let fm = FileManager.default
        let folder = root.appendingPathComponent("sample")
        let clips = folder.appendingPathComponent("剪藏")
        let files = clips.appendingPathComponent("attachments")
        try fm.createDirectory(at: files, withIntermediateDirectories: true)
        let bytes = Data((0..<(1024 * 1024 + 123)).map { UInt8(truncatingIfNeeded: $0) })
        try bytes.write(to: files.appendingPathComponent("sample.png"))
        try "# Mac USB\n\n合成资料 ==测试==\n\n![](attachments/sample.png)\n".write(to: clips.appendingPathComponent("Mac USB.md"), atomically: true, encoding: .utf8)
        let store = PersonalStore(folder: root.appendingPathComponent("store"))
        let share = PersonalShare(store: store, caches: root.appendingPathComponent("cache"),
            defaults: nil, port: 0, load: { _ in throw URLError(.notConnectedToInternet) },
            discard: { _ in throw URLError(.cancelled) })
        defer { share.turnOff() }
        share.turnOn(try LibraryLocation(folder))
        for _ in 0..<300 {
            if share.phase == .on { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        try #require(share.phase == .on)
        let native = ProcessInfo.processInfo.environment["SPARK_USB_NATIVE"] == "1"
        if native {
            share.connectAndroid()
            for _ in 0..<500 {
                if share.androidState == .ready || !share.androidState.running { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            try #require(share.androidState == .ready)
        }
        share.pair()
        let link = try #require(share.link)
        let near = try PairingLink(service: .personal, route: ServiceRoute(addresses: [URL(string: "https://127.0.0.1:19876")!],
            certificate: link.route.certificate), code: link.code)
        try String(share.openPort).write(to: root.appendingPathComponent("port"), atomically: true, encoding: .utf8)
        try near.text().write(to: root.appendingPathComponent("link"), atomically: true, encoding: .utf8)
        var previous = (0, 0)
        for _ in 0..<3600 {
            if native && previous.0 == 0 && fm.fileExists(atPath: root.appendingPathComponent("disconnect").path) {
                let first = try #require(share.androidCable)
                previous = first.traffic
                try #require(previous.0 > 0 && previous.1 > bytes.count)
                share.disconnectAndroid()
                try await Task.sleep(for: .seconds(2))
                share.connectAndroid()
                for _ in 0..<200 {
                    if share.androidState == .ready || !share.androidState.running { break }
                    try await Task.sleep(for: .milliseconds(50))
                }
                try #require(share.androidState == .ready)
                try Data().write(to: root.appendingPathComponent("reconnect"))
            }
            if let request = share.request, let label = try? String(contentsOf: root.appendingPathComponent("approval"), encoding: .utf8) {
                try #require(request.label == "Spark USB fixture" && label == request.digits)
                share.answer(request, allow: true)
            }
            if fm.fileExists(atPath: root.appendingPathComponent("done").path) {
                let docs = fm.enumerator(at: folder, includingPropertiesForKeys: nil)!.compactMap { $0 as? URL }.filter { $0.pathExtension == "md" }
                #expect(docs.filter { (try? String(contentsOf: $0, encoding: .utf8))?.contains("USB-return-123") == true }.count == 1)
                if native {
                    let cable = try #require(share.androidCable)
                    let (up, down) = cable.traffic
                    try #require(up > 0 && down > 0 && down + previous.1 > bytes.count)
                    try "\(up + previous.0) \(down + previous.1)".write(to: root.appendingPathComponent("traffic"), atomically: true, encoding: .utf8)
                    share.disconnectAndroid()
                    #expect(share.androidState == .off)
                }
                return
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        Issue.record("USB client did not finish")
    }
}
