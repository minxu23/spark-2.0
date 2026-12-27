import Foundation
import Testing
@testable import SparkMac

@MainActor @Suite(.serialized)
struct PictureBackfillTests {
    private static let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

    @Test func addressesThatOnePointZeroGotWrongAreSetRight() throws {
        func url(_ text: String) throws -> URL { try #require(URL(string: text)) }
        #expect(MissingPicture.corrected(try url("https://arxiv.org/html/2512.00001/2512.00001v1/assets/x1.png")).absoluteString == "https://arxiv.org/html/2512.00001v1/assets/x1.png")
        for same in ["https://arxiv.org/html/2512.00001v1/x1.png", "https://arxiv.org/html/2512.00001v1/2512.00001v1_fig.png",
                     "https://arxiv.org/html/2512.00001/2512.00002v1/x1.png", "https://example.com/html/a/a/x.png", "https://arxiv.org/abs/2512.00001"] {
            #expect(MissingPicture.corrected(try url(same)).absoluteString == same)
        }
        #expect(MissingPicture.fallbacks(try url("https://i.ytimg.com/vi/abc/maxresdefault.jpg")).map(\.absoluteString)
                == ["https://i.ytimg.com/vi/abc/hqdefault.jpg", "https://i.ytimg.com/vi/abc/mqdefault.jpg"])
        #expect(MissingPicture.fallbacks(try url("https://example.com/_next/image?url=https%3A%2F%2Fimg.youtube.com%2Fvi%2Fabc%2Fmaxresdefault.jpg&w=2560")).map(\.absoluteString)
                == ["https://img.youtube.com/vi/abc/hqdefault.jpg", "https://img.youtube.com/vi/abc/mqdefault.jpg"])
        #expect(MissingPicture.fallbacks(try url("https://example.com/maxresdefault.jpg")).isEmpty)
    }

    @Test func allMissingPicturesAreFetchedAtOnceAndTheRestIsNamed() async throws {
        let location = try LibraryLocation(WorkflowTests().root())
        let names = ["0000000000000001.png", "0000000000000002.png", "0000000000000003.png"]
        try LibraryWriter.write(location, path: "Spark/剪藏/缺图.md", text: "# 缺图\n\n" + names.map { "![](attachments/\($0))" }.joined(separator: "\n\n") + "\n")
        let folder = location.folder.appendingPathComponent("Spark/剪藏")
        try JSONEncoder().encode(["images": [names[0]: "https://i.ytimg.com/vi/abc/maxresdefault.jpg", names[1]: "https://example.com/gone.png"]])
            .write(to: folder.appendingPathComponent(".image-sources.json"))
        let library = try await LocalLibrary.load(LocalLibrary.scan(location))
        let missing = PictureBackfill.scan(library)
        #expect(missing.map(\.picture?.path).count == 3)
        let png = Self.png
        let report = await PictureBackfill.run(missing, load: { address in
            if address.lastPathComponent == "hqdefault.jpg" { return png }
            throw URLError(.badServerResponse)
        }, permits: { true }) { _, _ in }
        #expect(report.found == 3 && report.fetched == 1 && !report.isStopped)
        #expect(Set(report.left.map(\.reason)) == [PictureBackfill.noAddress, "原网址打不开"])
        #expect(try Data(contentsOf: folder.appendingPathComponent("attachments/" + names[0])) == png)
        #expect(PictureBackfill.scan(library).count == 2)
    }

    @Test func whatWasNotTriedAfterStoppingIsStillCounted() async throws {
        let location = try LibraryLocation(WorkflowTests().root())
        let names = (1...9).map { String(format: "%016d.png", $0) }
        try LibraryWriter.write(location, path: "Spark/剪藏/缺图.md", text: "# 缺图\n\n" + names.map { "![](attachments/\($0))" }.joined(separator: "\n\n") + "\n")
        try JSONEncoder().encode(["images": Dictionary(uniqueKeysWithValues: names.map { ($0, "https://example.com/\($0)") })])
            .write(to: location.folder.appendingPathComponent("Spark/剪藏/.image-sources.json"))
        let missing = try await PictureBackfill.scan(LocalLibrary.load(LocalLibrary.scan(location)))
        let png = Self.png
        let report = await PictureBackfill.run(missing, load: { _ in png }, permits: { false }) { _, _ in }
        #expect(report.isStopped && report.fetched == 0)
        #expect(report.left.map(\.reason) == [PictureBackfill.stopped] && report.left.map(\.count) == [9])
    }
}
