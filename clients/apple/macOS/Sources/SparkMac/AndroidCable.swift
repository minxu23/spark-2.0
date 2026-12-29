import Darwin
import Foundation
import SparkUSB

/// AOA carries opaque TLS records. Only the running Personal listener can be reached.
final class AndroidCable: @unchecked Sendable {
    enum State: Equatable, Sendable {
        case off, looking, waiting, ready, active, failed(String)
        var running: Bool {
            switch self {
            case .off, .failed: false
            default: true
            }
        }
    }

    private let port: UInt16
    private let report: @Sendable (State) -> Void
    private let lock = NSLock()
    private var cancelled = false
    private var stopped: Bool { lock.withLock { cancelled } }
    private let downstream = DispatchQueue(label: "spark.android.downstream")
    protocol Endpoint: Sendable {
        func read(_ bytes: inout [UInt8]) -> Int
        func write(_ bytes: [UInt8], count: Int) -> Bool
    }

    // A single reader and a single writer. Close only after draining the downstream queue.
    private struct USB: Endpoint, @unchecked Sendable {
        let pipe: OpaquePointer
        func read(_ bytes: inout [UInt8]) -> Int {
            Int(spark_read_phone(pipe, &bytes, 16384, 300))
        }
        func write(_ bytes: [UInt8], count: Int) -> Bool {
            spark_write_phone(pipe, bytes, UInt32(count)) != 0
        }
    }
    private var received = 0
    private var sent = 0
    var traffic: (Int, Int) { lock.withLock { (received, sent) } }

    init(port: UInt16, report: @escaping @Sendable (State) -> Void) {
        self.port = port
        self.report = report
    }

    // The interface belongs to one relay at a time. A new session must wait until
    // the old reader has drained its writes and closed its USB interface.
    private static let sessions = DispatchQueue(label: "spark.android.usb")
    func start() {
        Self.sessions.async {
            guard !self.stopped else { return }
            self.run()
        }
    }

    func stop() { lock.withLock { cancelled = true } }

    private func run() {
        var phone = SparkPhone()
        let count = spark_find_phone(&phone)
        guard count == 1 else {
            report(.failed(count > 1 ? "请只连接一部 Android 手机。" : "未找到支持的手机。请解锁 Fold 7，使用可传输数据的线缆连接，必要时选择文件传输。"))
            return
        }
        guard !stopped else { return }
        if phone.accessory == 0 {
            let location = phone.location
            guard spark_switch_phone(phone) != 0 else {
                return report(.failed("无法切换 USB 模式。请结束文件传输，解锁手机后重新连接。"))
            }
            report(.waiting)
            for _ in 0..<80 {
                guard !stopped else { return }
                Thread.sleep(forTimeInterval: 0.25)
                phone = SparkPhone()
                if spark_find_phone(&phone) == 1 && phone.accessory != 0 && phone.location == location { break }
                phone = SparkPhone()
            }
            guard phone.accessory != 0 else {
                return report(.failed("未等到 USB 配件。请在 Mac 和手机上允许连接，然后重试。"))
            }
        }
        for _ in 0..<12 {
            guard !stopped else { return }
            if let opened = spark_open_phone(phone) {
                report(.ready)
                let failure = relay(USB(pipe: opened))
                if stopped { _ = spark_write_phone(opened, [3, 0, 0, 0, 0, 0, 0], 7) }
                spark_close_phone(opened)
                report(.failed(failure ?? "数据线已断开，请重新连接。"))
                return
            }
            Thread.sleep(forTimeInterval: 0.25)
        }
        report(.failed("无法打开 USB 配件，请关闭占用它的程序后重试。"))
    }

    enum Frame {
        static let limit = 15 * 1024
        static func size(_ length: Int) -> Int { 7 + length + ((7 + length) % 64 == 0 ? 1 : 0) }
        static func valid(_ bytes: [UInt8], _ count: Int) -> Bool {
            guard count >= 7, count <= bytes.count else { return false }
            let length = Int(bytes[5]) * 256 + Int(bytes[6])
            guard length <= limit, count == size(length), count == length + 7 || bytes[count-1] == 0 else { return false }
            switch bytes[0] {
            case 1, 3: return length == 0
            case 2: return length > 0
            default: return false
            }
        }
    }

    private func localSocket() -> Int32 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return -1 }
        var yes: Int32 = 1
        var timeout = timeval(tv_sec: 3, tv_usec: 0)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
        let ok = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, 4) == 0 &&
            setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout))) == 0 &&
            withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0 }
            }
        if !ok { close(fd); return -1 }
        return fd
    }

    @discardableResult func relay(_ opened: any Endpoint) -> String? {
        var input = [UInt8](repeating: 0, count: 16384)
        var channel = [UInt8]()
        var fd: Int32 = -1
        func finish() {
            if fd >= 0 {
                shutdown(fd, SHUT_RDWR)
                downstream.sync {}
                close(fd)
                fd = -1
            }
        }
        defer { finish() }
        while !stopped {
            let count = opened.read(&input)
            if count == 0 { continue }
            guard count > 0, !stopped else { return nil }
            guard Frame.valid(input, count) else { return "USB 数据格式不正确，请检查两端的 Spark 版本。" }
            let id = Array(input[1...4])
            guard id.contains(where: { $0 != 0 }) else { return "USB 连接编号无效，请重新连接。" }
            if input[0] == 1 {
                finish()
                channel = id
                fd = localSocket()
                guard fd >= 0 else { return "无法连接本机同步服务，请检查共享状态。" }
                if received == 0 { report(.active) }
                downstream.async { [fd] in self.reply(fd, id, opened) }
            } else if fd >= 0 && id == channel {
                if input[0] == 3 { finish(); continue }
                let end = 7 + Int(input[5]) * 256 + Int(input[6])
                var offset = 7
                while offset < end {
                    let n = input.withUnsafeBytes { send(fd, $0.baseAddress!.advanced(by: offset), end - offset, 0) }
                    if n <= 0 { finish(); break }
                    offset += n
                    lock.withLock { received += n }
                }
            }
        }
        return nil
    }

    private func reply(_ fd: Int32, _ id: [UInt8], _ opened: any Endpoint) {
        var output = [UInt8](repeating: 0, count: Frame.limit + 8)
        output[1...4] = id[...]
        while !stopped {
            let n = max(0, output.withUnsafeMutableBytes { recv(fd, $0.baseAddress!.advanced(by: 7), Frame.limit, 0) })
            output[0] = n == 0 ? 3 : 2
            output[5] = UInt8(n >> 8)
            output[6] = UInt8(n & 255)
            output[7 + n] = 0
            guard !stopped else { return }
            if !opened.write(output, count: Frame.size(n)) { stop(); return }
            lock.withLock { sent += n }
            if n == 0 { return }
        }
    }
}
