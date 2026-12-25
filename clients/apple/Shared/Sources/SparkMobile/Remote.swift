import Foundation
import Observation
import SparkCore

/// One answer of the service, such as the counts of the shelf. An earlier answer stays until a new one arrives.
@MainActor @Observable public final class Remote<Value: Sendable> {
    public private(set) var value: Value?
    public private(set) var loading = false
    public private(set) var problem: String?
    /// When the value on the screen was asked for.
    private(set) var asked: Date?

    @ObservationIgnored weak var connection: Connection?
    @ObservationIgnored private let fetch: @MainActor (ReadingClient) async throws -> Value
    private var round = 0

    init(_ fetch: @escaping @MainActor (ReadingClient) async throws -> Value) { self.fetch = fetch }

    public func load() async {
        guard let connection, !connection.ended else { return }
        round += 1
        let round = round
        let asked = Date()
        loading = true
        problem = nil
        do {
            let new = try await fetch(connection.client)
            guard round == self.round, !connection.ended else { return }
            (value, loading, self.asked) = (new, false, asked)
        } catch {
            guard round == self.round else { return }
            loading = false
            guard !(error is CancellationError), !Task.isCancelled else { return }
            if (error as? ReadingProblem)?.hidesContent == true { value = nil }
            problem = MobileSession.message(error)
            await connection.session?.check(error, from: connection)
        }
    }

    /// An answer on its way counts no more.
    func clear() {
        round += 1
        (value, loading, problem) = (nil, false, nil)
    }

    func change(_ edit: (Value) -> Value) { value = value.map(edit) }
}
