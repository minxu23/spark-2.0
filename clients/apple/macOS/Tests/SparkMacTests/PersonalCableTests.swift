import Foundation
import Network
import SparkCore
@testable import SparkMobile
import Testing
@testable import SparkMac

/// Instead of `usbmuxd`: the "device" is this Mac itself.
private struct Loopback: CableMux {
    func devices(on queue: DispatchQueue, _ done: @escaping @Sendable ([Int]) -> Void) { queue.async { done([1]) } }

    func connect(_ device: Int, port: UInt16, on queue: DispatchQueue, _ done: @escaping @Sendable (NWConnection?) -> Void) {
        let connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        connection.stateUpdateHandler = { [weak connection] state in
            guard let connection else { return }
            switch state {
            case .ready:
                connection.stateUpdateHandler = nil
                done(connection)
            case .failed, .waiting:
                connection.stateUpdateHandler = nil
                connection.cancel()
                done(nil)
            default: break
            }
        }
        connection.start(queue: queue)
    }
}

@Suite(.serialized) struct PersonalCableTests {
    private func wait(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<500 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    @Test func requestsGoThroughTheCableWithTheirCertificate() async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent("cable-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let identity = try PersonalIdentity.load(PersonalStore(folder: folder))
        // Larger than one receive, so that several pieces go through the tunnel.
        let large = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0) })
        let (states, tell) = AsyncStream.makeStream(of: PersonalServer.State.self)
        let server = try PersonalServer(identity, port: 0, tell: { tell.yield($0) }, answer: { request in
            request.operation == "file" ? .init(body: large, isFile: true) : .init(body: Data(#"{"id":"d","state":"allowed","expires":0,"service":"personal"}"#.utf8))
        })
        defer { server.stop() }
        var iterator = states.makeAsyncIterator()
        guard case .ready(let serverPort) = await iterator.next() else { return #expect(Bool(false), "The server did not start") }

        let port = UInt16.random(in: 20000..<60000)
        let link = CableLink(port: port)
        link.start { }
        defer { link.stop() }
        #expect(await wait { link.openPort == port })
        #expect(link.address == nil)
        let cable = PersonalCable(Loopback(), serverPort: serverPort, devicePort: port, every: 0.1)
        defer { cable.stop() }
        #expect(await wait { link.address != nil })

        // An address of the network that nobody answers at: what succeeds went over the cable.
        let route = try ServiceRoute(addresses: [URL(string: "https://127.0.0.1:1")!], certificate: identity.fingerprint)
        let client = MacClient(route: route, token: String(repeating: "a", count: 43))
        for _ in 0..<3 {
            #expect(await wait { link.address != nil })
            await client.take(cable: link.address)
            #expect(try await client.status().state == .allowed)
            #expect(await client.isByCable)
            #expect(try await client.data("file", [:]) == large)
        }

        // Another computer on the cable does not pass for the Mac.
        let stranger = MacClient(route: try ServiceRoute(addresses: route.addresses, certificate: String(repeating: "0", count: 64)), token: String(repeating: "a", count: 43))
        #expect(await wait { link.address != nil })
        await stranger.take(cable: link.address)
        await #expect(throws: ReadingProblem.self) { try await stranger.status() }

        // Spark is left on the device, and opened again.
        link.stop()
        #expect(await wait { link.address == nil })
        link.start { }
        #expect(await wait { link.address != nil })
    }

    @Test func usbmuxdIsReadAsItWrites() throws {
        let packet = try #require(UsbMux.packet(["MessageType": "ListDevices"]))
        #expect(UsbMux.length(packet.prefix(16)) == packet.count - 16)
        let list: [String: Any] = ["DeviceList": [
            ["DeviceID": 3, "Properties": ["ConnectionType": "USB"]],
            ["DeviceID": 4, "Properties": ["ConnectionType": "Network"]]
        ]]
        #expect(UsbMux.plugged(try PropertyListSerialization.data(fromPropertyList: list, format: .xml, options: 0)) == [3])
        #expect(UsbMux.isConnected(try PropertyListSerialization.data(fromPropertyList: ["Number": 0], format: .xml, options: 0)))
        #expect(!UsbMux.isConnected(try PropertyListSerialization.data(fromPropertyList: ["Number": 3], format: .xml, options: 0)))
        #expect(!UsbMux.isConnected(nil))
    }

    @Test func onlyTheDeviceItselfReachesItsPorts() {
        #expect(CableLink.isOwn(.hostPort(host: "127.0.0.1", port: 1)))
        #expect(CableLink.isOwn(.hostPort(host: "::1", port: 1)))
        #expect(!CableLink.isOwn(.hostPort(host: "192.168.1.5", port: 1)))
        #expect(!CableLink.isOwn(.hostPort(host: "172.20.10.1", port: 1)))
    }
}
