import Foundation
import Testing

/// Collecting one episode has gone missing from the phone before: it sat two
/// taps down, behind a control that only names the saved range. The phone app
/// has no test target of its own, so this reads its source.
struct EpisodeEntryTests {
    @Test func podcastPageShowsCollectingOneEpisode() throws {
        let shelf = try source("CatalogMediaShelf.swift")
        let start = try #require(shelf.range(of: "private var controls: some View {"))
        let end = try #require(shelf.range(of: "private var modes: some View {"))
        // The row that is always on the page, not a sheet or a menu.
        #expect(shelf[start.lowerBound..<end.lowerBound].contains("collect"))
        let button = try #require(shelf.range(of: "private var collect: some View {"))
        let body = shelf[button.lowerBound...].prefix(700)
        #expect(body.contains("kind == .podcast"))
        #expect(body.contains("action: collectEpisode"))
        #expect(body.contains("\"catalog.podcast.collect\""))
    }

    private func source(_ name: String) throws -> String {
        var apple = URL(filePath: #filePath)
        for _ in 0..<4 { apple.deleteLastPathComponent() }
        return try String(contentsOf: apple.appending(path: "iOS/Spark/\(name)"), encoding: .utf8)
    }
}
