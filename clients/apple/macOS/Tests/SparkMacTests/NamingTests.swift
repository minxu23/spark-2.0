import Foundation
import Testing
@testable import SparkMac

/// The samples in `contracts/formats/naming-samples.json`.
@Suite struct NamingTests {
    private struct Samples: Decodable {
        struct Stem: Decodable { let title, day, stem: String }
        struct Edition: Decodable { let weekly: Bool; let stamp, title, file: String }
        struct Collision: Decodable { let stem, source, time: String; let names: [String] }
        let fileStems: [Stem]
        let editions: [Edition]
        let collisions: [Collision]
        let earlierNumbered: [String]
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

    @Test func takenNames() throws {
        let samples = try samples()
        for sample in samples.collisions {
            let parts = sample.time.split(separator: ":").compactMap { Int($0) }
            let time = parts.count == 3 ? Calendar(identifier: .gregorian).date(from:
                DateComponents(year: 2026, month: 12, day: 20, hour: parts[0], minute: parts[1], second: parts[2])) : nil
            let names = DistinctName.candidates(sample.stem, source: sample.source, time: time, identity: "x")
            // The last one carries the mark of the content, which the samples leave open.
            #expect(Array(names.dropLast()) == sample.names)
        }
        for file in samples.earlierNumbered { #expect(DistinctName.matches(file, stem: "20261220_标题"), "\(file)") }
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
