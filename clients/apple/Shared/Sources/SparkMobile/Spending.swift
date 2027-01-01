import Foundation
import Observation

/// 「联网与花费」: the one switch and the daily limit of everything that Spark asks a model or the web for on its own,
/// which is 「最近关注」, 「机构观点」 and tasks of the agent. What the person taps to have done is not counted here.
///
/// Every paid request goes through `metered`, so that nothing has to add up its own.
@MainActor @Observable public final class Spending {
    struct Saved: Codable, Equatable {
        var version = 1
        var isOn = false
        /// In US dollars.
        var limit = Spending.suggested
        var day: Date?
        var spent = 0.0
        /// Some of today's sum was worked out from list prices.
        var isEstimate = false
        /// A model without a known price took part.
        var isAssumed = false
        var isStopped = false
    }

    /// What stands in the field until the person enters something else.
    public nonisolated static let suggested = 1.0

    public struct Stopped: LocalizedError, Equatable {
        public let errorDescription: String?
    }

    /// Refused before anything was sent, by a limit of the app that carries the request.
    public struct Unsent: LocalizedError, Equatable {
        public let errorDescription: String?
        public init(errorDescription: String?) { self.errorDescription = errorDescription }
    }

    private(set) var saved = Saved()
    @ObservationIgnored private var file: URL?
    /// Held for requests that are on their way. Most of it comes back.
    @ObservationIgnored private var holding = 0.0

    public init() {}

    // MARK: Keeping

    func open(_ folder: URL) {
        let new = folder.appending(path: "spending.json")
        guard file != new else { return }
        (file, saved) = (nil, Saved())
        if FileManager.default.fileExists(atPath: new.path) {
            guard let old = Self.read(new) else { return }
            saved = old
        }
        file = new
    }

    private static func read(_ file: URL) -> Saved? {
        guard let data = try? Data(contentsOf: file), let kept = try? JSONDecoder().decode(Saved.self, from: data), kept.version == 1 else { return nil }
        return kept
    }

    @discardableResult private func change(_ change: (inout Saved) -> Void) -> Bool {
        guard let file else { return false }
        if FileManager.default.fileExists(atPath: file.path), Self.read(file) == nil { return false }
        var new = saved
        change(&new)
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Also on a locked phone, where a task may go on.
        do { try JSONEncoder().encode(new).write(to: file, options: .atomic) } catch { return false }
        saved = new
        return true
    }

    // MARK: What the person sees and sets

    public var isOn: Bool { saved.isOn }
    public var limit: Double { saved.limit }

    public func turn(on: Bool) { change { $0.isOn = on } }

    /// False when it is no amount that can be a limit.
    @discardableResult public func set(limit: Double) -> Bool {
        guard limit.isFinite, limit >= 0.1, limit <= 100 else { return false }
        // The page keeps what stands in the field whenever it is left.
        guard limit != saved.limit else { return true }
        return change { ($0.limit, $0.isStopped) = (limit, false) }
    }

    private nonisolated static func today(_ now: Date) -> Date { Calendar.current.startOfDay(for: now) }
    private func current(_ now: Date) -> Bool { saved.day == Self.today(now) }

    public func spent(now: Date = .now) -> Double { current(now) ? saved.spent : 0 }
    public func isEstimate(now: Date = .now) -> Bool { current(now) && saved.isEstimate }
    public func isAssumed(now: Date = .now) -> Bool { current(now) && saved.isAssumed }
    public func isStopped(now: Date = .now) -> Bool { current(now) && (saved.isStopped || saved.spent >= saved.limit) }

    public static func dollars(_ amount: Double) -> String {
        "$" + (amount == amount.rounded() ? String(Int(amount)) : String(format: "%.2f", amount))
    }

    /// 「今天已花$0.42（估算），上限$1。」
    public func words(now: Date = .now) -> String {
        "今天已花\(Self.dollars(spent(now: now)))\(isEstimate(now: now) ? "（估算）" : "")，上限\(Self.dollars(limit))。" + (isStopped(now: now) ? "今天已停，明天恢复。" : "")
    }

    // MARK: Prices

    struct Price: Equatable {
        /// US dollars for a million tokens.
        let input, output: Double
        var isKnown = true

        func cost(_ read: Double, _ written: Double) -> Double { (read * input + written * output) / 1_000_000 }
    }

    /// Anthropic's list prices of December 2026. Haiku stands with its higher step.
    private nonisolated static let list: [String: (Double, Double)] = [
        "claude-fable-5-2": (8, 40), "claude-fable-5-1": (10, 50), "claude-fable-5": (10, 50),
        "claude-opus-5-6": (4, 20), "claude-opus-5-5": (4, 20), "claude-opus-5": (5, 25),
        "claude-sonnet-5-6": (2, 10), "claude-sonnet-5-5": (2, 10), "claude-sonnet-5": (2, 10), "claude-sonnet-4-6": (3, 15),
        "claude-haiku-5-5": (0.5, 2.5), "claude-haiku-4-5": (1, 5)
    ]
    /// For a model whose price nobody here knows: high, so that the limit holds. Never nothing.
    nonisolated static let unknown = Price(input: 10, output: 50, isKnown: false)
    nonisolated static let search = 0.01

    nonisolated static func price(_ model: String) -> Price {
        let name = ModelChoice.short(model.lowercased()).replacing(".", with: "-")
        return list[name].map { Price(input: $0.0, output: $0.1) } ?? unknown
    }

    // MARK: Requests

    /// Holds back what a request may cost before it is sent, so that nothing is lost when Spark ends meanwhile.
    private func reserve(_ amount: Double, now: Date) throws {
        let spent = spent(now: now), limit = limit
        guard isOn else { throw Stopped(errorDescription: "「联网与花费」已关闭。") }
        guard spent + amount <= limit else {
            // The day is over only when it would not fit even after what is on its way has come back.
            if spent - holding + amount > limit {
                change { if $0.day == Self.today(now) { $0.isStopped = true } else { ($0.day, $0.spent, $0.isStopped, $0.isEstimate, $0.isAssumed) = (Self.today(now), 0, true, false, false) } }
            }
            throw Stopped(errorDescription: "今天的花费上限是\(Self.dollars(limit))，已花\(Self.dollars(spent))，这一次可能超过上限，先停下，明天恢复。")
        }
        guard add(amount, estimate: false, assumed: false, now: now) else { throw Stopped(errorDescription: "花费记不下来，先不发请求。请解锁后再试。") }
        holding += amount
    }

    @discardableResult private func add(_ amount: Double, estimate: Bool, assumed: Bool, now: Date) -> Bool {
        change {
            if $0.day != Self.today(now) { ($0.day, $0.spent, $0.isStopped, $0.isEstimate, $0.isAssumed) = (Self.today(now), 0, false, false, false) }
            $0.spent = max(0, $0.spent + amount)
            if estimate { $0.isEstimate = true }
            if assumed { $0.isAssumed = true }
        }
    }

    /// Puts what a request did cost in the place of what was held for it on `day`.
    private func settle(_ cost: Double, for held: Double, of day: Date, estimate: Bool, assumed: Bool, now: Date) {
        holding = max(0, holding - held)
        // What was held on another day is not taken from this one.
        add(day == Self.today(now) ? cost - held : cost, estimate: estimate, assumed: assumed, now: now)
    }

    /// Failures with which nothing has left the phone.
    private nonisolated static let unsent: Set<URLError.Code> = [.notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff, .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost]

    /// Wraps the way out to a model: asks before each request and writes down after it.
    ///
    /// `now` is for tests.
    public func metered(_ load: @escaping Assistant.Load, now: @escaping @Sendable () -> Date = { .now }) -> Assistant.Load {
        { [weak self] request in
            // GitHub's search costs nothing.
            guard request.url?.host() != "api.github.com" else { return try await load(request) }
            guard let self else { throw CancellationError() }
            let asked = Spending.asked(request), sent = now(), day = Spending.today(sent)
            try await self.reserve(asked.held, now: sent)
            let answer: (data: Data, status: Int)
            do { answer = try await load(request) } catch {
                // What may have left the phone may be paid for in full.
                let isUnsent = error is Spending.Unsent || (error as? URLError).map { Spending.unsent.contains($0.code) } ?? false
                await self.settle(isUnsent ? 0 : asked.held, for: asked.held, of: day, estimate: !isUnsent, assumed: !isUnsent && !asked.price.isKnown, now: now())
                throw error
            }
            let paid = answer.status == 200 ? Spending.paid(answer.data, asked) : (cost: 0, estimate: false)
            await self.settle(paid.cost, for: asked.held, of: day, estimate: paid.estimate, assumed: paid.estimate && !asked.price.isKnown, now: now())
            return answer
        }
    }

    struct Asked: Equatable, Sendable {
        let held: Double
        let price: Price
        /// What the searches of this request may cost on their own.
        var searches = 0.0
    }

    nonisolated static func asked(_ request: URLRequest) -> Asked {
        let body = request.httpBody ?? Data()
        let value = (try? ForeignJSON.object(body)) as? [String: Any] ?? [:]
        let price = price(value["model"] as? String ?? "")
        // A Chinese character is three bytes and about one token; other words are cheaper than that.
        let read = Double(body.count) / 3
        // All that the answer is allowed to be.
        let limit = (value["max_tokens"] ?? value["max_completion_tokens"]) as? Int ?? 4000
        var asked = Asked(held: price.cost(read, Double(limit)), price: price)
        if let tools = value["tools"] as? [[String: Any]], tools.contains(where: { ($0["type"] as? String)?.contains("web_search") == true }) {
            asked.searches = Double(FocusSearch.uses) * search
            // The pages that are found are read too.
            asked = Asked(held: asked.held + price.cost(30_000, 0) + asked.searches, price: price, searches: asked.searches)
        }
        return asked
    }

    nonisolated static func paid(_ data: Data, _ asked: Asked) -> (cost: Double, estimate: Bool) {
        guard let usage = ((try? ForeignJSON.object(data)) as? [String: Any])?["usage"] as? [String: Any] else { return (asked.held, true) }
        func number(_ key: String, _ from: [String: Any]) -> Double? { (from[key] as? NSNumber)?.doubleValue }
        // OpenRouter says what it took.
        if let cost = number("cost", usage), cost > 0 { return (cost, false) }
        let searches = (usage["server_tool_use"] as? [String: Any]).flatMap { number("web_search_requests", $0) } ?? 0
        if let read = number("input_tokens", usage) {
            let all = read + 1.25 * (number("cache_creation_input_tokens", usage) ?? 0) + 0.1 * (number("cache_read_input_tokens", usage) ?? 0)
            return (asked.price.cost(all, number("output_tokens", usage) ?? 0) + searches * search, true)
        }
        if let read = number("prompt_tokens", usage) { return (asked.price.cost(read, number("completion_tokens", usage) ?? 0) + asked.searches, true) }
        return (asked.held, true)
    }
}
