import Foundation

public struct CapturePolicy {
    public struct HTTPFailure: LocalizedError {
        public let status: Int
        public init(status: Int) { self.status = status }
        public var errorDescription: String? { "网页未能打开（HTTP \(status)）。请核对原链接。" }
    }

    public struct Blocked: LocalizedError {
        public let status: Int?
        public var errorDescription: String? {
            if let status { return "网站暂时拒绝了请求（HTTP \(status)）。请稍后再试。" }
            return "网站要求完成验证，请打开原网页。"
        }
    }

    static func check(_ status: Int) throws {
        if [403, 429, 503].contains(status) { throw Blocked(status: status) }
        guard (200..<300).contains(status) else {
            throw HTTPFailure(status: status)
        }
    }

    @MainActor static func retry<T>(
        wait: () async throws -> Void = { try await Task.sleep(for: .seconds(5)) },
        read: () async throws -> T
    ) async throws -> T {
        do { return try await read() }
        catch is Blocked {
            try Task.checkCancellation()
            try await wait()
            try Task.checkCancellation()
            return try await read()
        }
    }

    private var visited = Set<String>()
    @MainActor mutating func visit(_ url: URL, from origin: URL) -> Bool {
        guard WebCapture.allows(url, from: origin), visited.count < 3,
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return false }
        parts.fragment = nil
        guard let key = parts.string else { return false }
        return visited.insert(key).inserted
    }
}
