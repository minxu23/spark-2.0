import Foundation

/// The most requests that one episode may send to a model that charges for them, as said before anything goes out.
/// What was already translated and written is kept, so going on after a stop pays for the rest only.
final class CallBudget: @unchecked Sendable {
    /// Enough for an episode of several hours whose replies have to be asked again here and there.
    static let perEpisode = 240
    /// What an episode of one hour usually takes, and the tokens that go out and come back for it.
    static let usual = (calls: 30, input: 45_000, output: 32_000)
    @TaskLocal static var current: CallBudget?
    private let lock = NSLock()
    private var left: Int

    private let onTake: @Sendable () -> Void

    /// `onTake` writes down each request, so that going on later stays inside what was confirmed.
    init(_ most: Int = CallBudget.perEpisode, onTake: @escaping @Sendable () -> Void = {}) { (left, self.onTake) = (most, onTake) }

    func take() throws {
        lock.lock()
        defer { lock.unlock() }
        guard left > 0 else { throw LibraryWriter.Failure(Self.exhausted) }
        left -= 1
        onTake()
    }

    static let exhausted = "模型请求已到确认的次数，没有再发。原稿和已译的段落、已整理的分段都保留着，可以继续整理。"

    /// For the sheet that asks before anything is sent.
    static func notice(episodes: Int, target: ModelConnection) -> String {
        var text = "模型请求约\(episodes * usual.calls)次（按每期一小时估），最多\(episodes * perEpisode)次（每期\(perEpisode)次），到了就停"
        if let rate = ModelUsage.rate(target) {
            var sum = rate.charge(usual.input, usual.output) * Decimal(episodes), rounded = Decimal()
            NSDecimalRound(&rounded, &sum, 2, .up)
            text += "；费用约 $\(rounded)"
        } else {
            text += "；这个模型没有价格资料"
        }
        return text
    }
}
