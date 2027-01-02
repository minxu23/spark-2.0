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

    public static let paidBeginning = "网页只公开了文章的开头，其余部分需要订阅。请打开原网页阅读，或手动粘贴。"

    static func isMedium(_ url: URL) -> Bool {
        let host = url.host?.lowercased() ?? ""
        return host == "medium.com" || host.hasSuffix(".medium.com")
    }

    /// A publication of Medium under its own name sends a reader without cookies to medium.com once, which sends the reader
    /// straight back. Only this step is let through, and only when it names the site it came from.
    @MainActor static func isMediumIdentity(_ url: URL, from origin: URL) -> Bool {
        guard WebCapture.valid(url), ["medium.com", "www.medium.com"].contains(url.host?.lowercased() ?? ""), url.port == nil || url.port == 443,
              url.path.hasPrefix("/m/global-identity"),
              let back = URLComponents(url: url, resolvingAgainstBaseURL: true)?.queryItems?.first(where: { $0.name == "redirectUrl" })?.value,
              let target = URL(string: back) else { return false }
        return WebCapture.allows(target, from: origin)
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
