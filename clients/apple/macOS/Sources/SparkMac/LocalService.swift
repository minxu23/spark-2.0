import Foundation
import Observation
import SparkIngestion

/// One lease per confirmed library. No network listener and no global current library.
@MainActor final class LocalService {
    let location: LibraryLocation
    private(set) var active = true

    init(_ location: LibraryLocation) { self.location = location }

    func permits(_ candidate: LibraryLocation) -> Bool {
        active && !ServiceExit.isQuitting && candidate == location && (try? LibraryLocation(location.folder)) == location
    }

    func close() { active = false }

    func resume() { active = true }
}

extension LibraryJobs {
    var hasServiceWork: Bool { busy || task != nil || translation.running }

    /// Sources may change while the running task only checks them.
    var canEditSources: Bool { !busy && task == nil || checksOnly }

    /// A task that writes files works from the library as it was, and rescans when it ends.
    var holdsLibrary: Bool { hasServiceWork && !(checksOnly && !translation.running) }

    func waitUntilIdle() async {
        while holdsLibrary {
            await translation.waitForStop()
            await task?.value
            await Task.yield()
            // Some callers own their own task and expose only the busy flag.
            if busy && task == nil {
                await withCheckedContinuation { continuation in
                    withObservationTracking { _ = busy } onChange: { continuation.resume() }
                }
            }
        }
    }

    func accepts(_ location: LibraryLocation) -> Bool {
        !hasServiceWork && service.permits(location)
    }

    func stopService() {
        service.close()
        task?.cancel()
        review.stop()
        translation.stop()
    }

    func waitForServiceStop() async {
        let collection = task
        await translation.waitForStop()
        await collection?.value
        // Some callers own their own task and expose only the busy flag.
        while busy {
            await withCheckedContinuation { continuation in
                withObservationTracking { _ = busy } onChange: { continuation.resume() }
            }
        }
    }
}

struct TranslatedTurn: Identifiable, Sendable {
    let id: Int
    let original: String
    let translation: String

    var hasText: Bool { translation.contains { !$0.isWhitespace } }
}

extension EpisodeNotes {
    var translationParts: [String] { EpisodeService.chunks(paragraphs,budget:2400) }
    /// Keep the original even when no speaker can be identified from the transcript.
    func translated(resume: [TranslatedTurn] = [],
                    checkpoint: (TranslatedTurn) async throws -> Void = { _ in },
                    using generate: (String) async throws -> String) async throws -> [TranslatedTurn] {
        let parts = translationParts
        var pairs = [TranslatedTurn]()
        for (index, part) in parts.enumerated() {
            try Task.checkCancellation()
            guard index < resume.count, resume[index].id == index,
                  resume[index].original.utf8.elementsEqual(part.utf8), resume[index].hasText else { break }
            pairs.append(resume[index])
        }
        for (index, part) in parts.enumerated().dropFirst(pairs.count) {
            try Task.checkCancellation()
            let text = try await generate(part).trimmingCharacters(in: .whitespacesAndNewlines)
            try Task.checkCancellation()
            guard !text.isEmpty else { throw LibraryWriter.Failure("本机模型未返回完整译文，可以从已保存的段落继续。") }
            let pair = TranslatedTurn(id: index, original: part, translation: text)
            try await checkpoint(pair)
            pairs.append(pair)
        }
        try Task.checkCancellation()
        return pairs
    }
}
