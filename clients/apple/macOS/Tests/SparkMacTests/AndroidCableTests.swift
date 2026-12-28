import Foundation
import Darwin
import Testing
@testable import SparkMac

struct AndroidCableTests {
    @Test func payloadBoundaries() {
        for length in [1, 56, 57, 58, 505, 1017, 15359, 15360] {
            let size = AndroidCable.Frame.size(length)
            var bytes = [UInt8](repeating: 0, count: 16384)
            bytes[0] = 2
            bytes[4] = 1
            bytes[5] = UInt8(length >> 8)
            bytes[6] = UInt8(length & 255)
            #expect(size % 64 != 0)
            #expect(AndroidCable.Frame.valid(bytes, size))
            #expect(!AndroidCable.Frame.valid(bytes, size - 1))
            #expect(!AndroidCable.Frame.valid(bytes, size + 1))
            if size > length + 7 {
                bytes[size - 1] = 1
                #expect(!AndroidCable.Frame.valid(bytes, size))
            }
        }
    }

    @Test func malformedPackets() {
        for kind: UInt8 in [1, 3] {
            #expect(AndroidCable.Frame.valid([kind, 0, 0, 0, 1, 0, 0], 7))
            #expect(!AndroidCable.Frame.valid([kind, 0, 0, 0, 1, 0, 1, 0], 8))
        }
        for kind: UInt8 in [0, 2, 4, 255] {
            #expect(!AndroidCable.Frame.valid([kind, 0, 0, 0, 1, 0, 0], 7))
        }
        #expect(!AndroidCable.Frame.valid([], 7))
        #expect(!AndroidCable.Frame.valid([2, 0, 0, 0, 1, 255, 255], 7))
    }

    @MainActor @Test func cannotStartWithoutSharing() {
        let share = PersonalShare(defaults: nil)
        share.connectAndroid()
        #expect(share.androidState == .off)
        #expect(share.androidCable == nil)
        share.disconnectAndroid()
        #expect(!AndroidCable.State.failed("disconnected").running)
    }
}

private final class TestPhone: AndroidCable.Endpoint, @unchecked Sendable {
    private let lock = NSLock()
    private var frames: [[UInt8]] = [
        [1,0,0,0,2,0,0], [2,0,0,0,1,0,1,99], [2,0,0,0,2,0,3,7,8,9]
    ]
    private var replies = [[UInt8]]()
    var result: [[UInt8]] { lock.withLock { replies } }
    private let finished = DispatchSemaphore(value: 0)

    func read(_ bytes: inout [UInt8]) -> Int {
        if frames.isEmpty {
            _ = finished.wait(timeout: .now() + 4)
            return -1
        }
        let frame = frames.removeFirst()
        bytes.replaceSubrange(0..<frame.count, with: frame)
        return frame.count
    }

    func write(_ bytes: [UInt8], count: Int) -> Bool {
        lock.withLock { replies.append(Array(bytes.prefix(count))) }
        if bytes[0] == 3 { finished.signal() }
        return true
    }
}

extension AndroidCableTests {
    @Test func onlyCurrentChannelReachesListener() throws {
        let server = socket(AF_INET, SOCK_STREAM, 0)
        try #require(server >= 0)
        defer { close(server) }
        var address = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        address.sin_len = UInt8(length)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
        let bound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(server, $0, length) == 0 && getsockname(server, $0, &length) == 0
            }
        }
        try #require(bound)
        try #require(listen(server, 1) == 0)
        let cable = AndroidCable(port: UInt16(bigEndian: address.sin_port)) { _ in }
        let phone = TestPhone()
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            cable.relay(phone)
            done.signal()
        }
        var event = pollfd(fd: server, events: Int16(POLLIN), revents: 0)
        try #require(poll(&event, 1, 3000) > 0)
        let client = accept(server, nil, nil)
        try #require(client >= 0)
        defer { close(client) }
        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        _ = setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var data = [UInt8](repeating: 0, count: 3)
        let count = recv(client, &data, 3, MSG_WAITALL)
        #expect(count == 3)
        #expect(data == [7,8,9])
        let written = send(client, data, 3, 0)
        #expect(written == 3)
        shutdown(client, SHUT_WR)
        #expect(done.wait(timeout: .now() + 5) == .success)
        #expect(phone.result == [[2,0,0,0,2,0,3,7,8,9], [3,0,0,0,2,0,0]])
        #expect(cable.traffic.0 == 3)
        #expect(cable.traffic.1 == 3)
    }
}

private struct InvalidUSBPacket: AndroidCable.Endpoint {
    let input: [UInt8]
    func read(_ bytes: inout [UInt8]) -> Int {
        bytes.replaceSubrange(0..<input.count, with: input)
        return input.count
    }
    func write(_ bytes: [UInt8], count: Int) -> Bool { false }
}

extension AndroidCableTests {
    @Test func rejectsMalformedChannelBeforeOpeningListener() {
        let cable = AndroidCable(port: 0) { _ in }
        #expect(cable.relay(InvalidUSBPacket(input: [1,0,0,0,0,0,0]))?.contains("编号") == true)
        #expect(cable.relay(InvalidUSBPacket(input: [2,0,0,0,1,0,7]))?.contains("格式") == true)
        #expect(cable.traffic.0 == 0 && cable.traffic.1 == 0)
        cable.stop()
        #expect(cable.relay(InvalidUSBPacket(input: [1,0,0,0,1,0,0])) == nil)
    }
}
