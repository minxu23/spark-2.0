import Foundation

extension ResearchPipeline {
    /// Only for independent, already authorized requests. Order answers by input, not network speed.
    /// On failure stop admitting work and drain a previously sent sibling so it can checkpoint.
    func independent<Input: Sendable, Output: Sendable>(
        _ inputs: [Input],
        update: @MainActor ([Output]) -> Void,
        run: @escaping @MainActor @Sendable (Input) async throws -> Output
    ) async throws -> [Output] {
        if !overlapBatches || inputs.count < 2 || limit - calls < 2 {
            var answers: [Output] = []
            for input in inputs {
                try Task.checkCancellation()
                answers.append(try await run(input))
                update(answers)
            }
            return answers
        }
        return try await withThrowingTaskGroup(of: (Int, Output).self) { group in
            var ready = [Int: Output]()
            var next = 0, active = 0
            var failure: Error?
            while active > 0 || next < inputs.count {
                try Task.checkCancellation()
                while failure == nil && next < inputs.count && active < overlapWidth &&
                    (active == 0 || limit - calls > active) {
                    let index = next
                    group.addTask { (index, try await run(inputs[index])) }
                    next += 1
                    active += 1
                }
                if active == 0 { break }
                do {
                    guard let (index, answer) = try await group.next() else { break }
                    ready[index] = answer
                    update(inputs.indices.compactMap { ready[$0] })
                } catch {
                    if failure == nil { failure = error }
                }
                active -= 1
            }
            if let failure { throw failure }
            guard ready.count == inputs.count else { throw ResearchFailure("分批处理未完成，请从断点继续。") }
            return inputs.indices.compactMap { ready[$0] }
        }
    }
}
