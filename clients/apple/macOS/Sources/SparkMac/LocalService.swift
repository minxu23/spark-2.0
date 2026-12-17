import Foundation
import Observation
import SparkIngestion

/// One lease per confirmed library. No network listener and no global current library.
@MainActor final class LocalService {
    let location: LibraryLocation
    private(set) var active = true

    init(_ location: LibraryLocation) { self.location = location }

    func permits(_ candidate: LibraryLocation) -> Bool {
        active && candidate == location && (try? LibraryLocation(location.folder)) == location
    }

    func close() { active = false }
}

extension LibraryJobs {
    func accepts(_ location: LibraryLocation) -> Bool {
        !busy && service.permits(location)
    }

    func stopService() {
        translation.stop()
        translation = TranslationTask()
        service.close()
        task?.cancel()
    }
}

struct TranslatedTurn: Identifiable, Sendable {
    let id: Int
    let original: String
    let translation: String
}

extension EpisodeNotes {
    var translationParts: [String] { EpisodeService.chunks(paragraphs,budget:2400) }
    /// Keep the original even when no speaker can be identified from the transcript.
    func translated(resume: [TranslatedTurn] = [],
                    checkpoint: (TranslatedTurn) async throws -> Void = { _ in },
                    using generate: (String) async throws -> String) async throws -> [TranslatedTurn] {
        var pairs = [TranslatedTurn]()
        for (index, part) in translationParts.enumerated() {
            try Task.checkCancellation()
            if index < resume.count, resume[index].original == part {
                pairs.append(resume[index])
                continue
            }
            let text = try await generate(part).trimmingCharacters(in: .whitespacesAndNewlines)
            try Task.checkCancellation()
            guard !text.isEmpty else { throw LibraryIssue.noReadableFiles }
            let pair = TranslatedTurn(id: index, original: part, translation: text)
            pairs.append(pair)
            try await checkpoint(pair)
        }
        return pairs
    }
}
