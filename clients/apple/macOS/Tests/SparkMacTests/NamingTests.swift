import Foundation
import Testing
@testable import SparkMac

/// The samples in `contracts/formats/naming-samples.json`.
@Suite struct NamingTests {
    private struct Samples: Decodable {
        struct Stem: Decodable { let title, day, stem: String }
        struct Edition: Decodable { let weekly: Bool; let stamp, title, file: String }
        let fileStems: [Stem]
        let editions: [Edition]
    }

    private func samples() throws -> Samples {
        var root = URL(filePath: #filePath)
        for _ in 0..<6 { root.deleteLastPathComponent() }
        return try JSONDecoder().decode(Samples.self, from: Data(contentsOf: root.appendingPathComponent("contracts/formats/naming-samples.json")))
    }

    @Test func fileNames() throws {
        for sample in try samples().fileStems {
            #expect(LibraryWriter.datedArchiveStem(sample.title, day: sample.day) == sample.stem)
        }
    }

    @MainActor @Test func editions() async throws {
        let location = try LibraryLocation(WorkflowTests().root())
        let library = try await LocalLibrary.load(LocalLibrary.scan(location))
        for sample in try samples().editions {
            #expect(PeriodicReview.editionTitle(weekly: sample.weekly, stamp: sample.stamp) == sample.title)
            #expect(PeriodicReview.editionStamp(sample.title, weekly: sample.weekly) == sample.stamp)
            #expect(LibraryWriter.periodPath(library, weekly: sample.weekly, stamp: sample.stamp) == library.prefix + sample.file)
        }
    }

    @Test func clippedContentIsNamedByItsPublicationDay() throws {
        let now = try #require(Article.contentDate(["published": "2026-12-26"], ""))
        #expect(LibraryWriter.dayStamp(LibraryWriter.contentDay("2026-12-20", now: now)) == "20261220")
        #expect(LibraryWriter.contentDay("", now: now) == now)
        #expect(LibraryWriter.contentDay("昨天", now: now) == now)
        #expect(LibraryWriter.contentDay("2031-01-01", now: now) == now)
    }

    // An export of the same day, or a project folder, holds its name although it is no Markdown file.
    @Test func otherNamesCountAsTakenToo() throws {
        let location = try LibraryLocation(WorkflowTests().root())
        #expect(!LibraryWriter.occupied(location, "资料.zip"))
        try Data().write(to: location.folder.appendingPathComponent("资料.zip"))
        #expect(LibraryWriter.occupied(location, "资料.zip"))
    }
}
