import Foundation
import Testing
@testable import SparkMac

@MainActor
struct CloudArchiveValidationTests {
    // Python zipfile.ZipInfo("documents/0001.md"), payload "abc".
    private let zip = Data(base64Encoded: "UEsDBBQAAAAAAAAAIQDCQSQ1AwAAAAMAAAARAAAAZG9jdW1lbnRzLzAwMDEubWRhYmNQSwECFAMUAAAAAAAAACEAwkEkNQMAAAADAAAAEQAAAAAAAAAAAAAAgAEAAAAAZG9jdW1lbnRzLzAwMDEubWRQSwUGAAAAAAEAAQA/AAAAMgAAAAAA")!

    private func reject(_ data: Data, documents: Int = 1, programs: Int = 0) {
        do {
            try CloudArchive(zipBase64: "", documents: documents, programs: programs).verifyEntries(data)
            Issue.record("Unexpectedly accepted invalid archive")
        } catch {
            #expect((error as? ServiceConnection.Failure)?.code == 400)
        }
    }

    @Test func validExports() throws {
        try CloudArchive(zipBase64: "", documents: 1, programs: 0).verifyEntries(zip)
        try CloudArchive(zipBase64: "", documents: 0, programs: 0)
            .verifyEntries(Data([80, 75, 5, 6] + Array(repeating: 0, count: 18)))
    }

    @Test func malformedExports() {
        for length in 0..<zip.count { reject(zip.prefix(length)) }
        reject(zip + Data([0]))
        reject(zip, documents: 0, programs: 1)
        reject(zip, documents: Int.max)
        reject(zip, documents: 1000, programs: 1)
        reject(Data(count: 8 * 1024 * 1024 + 1))
        // Local header, payload, central directory, EOCD and matching forgeries.
        for offsets in [[0], [30], [47], [50], [92], [95], [113], [121], [123], [125],
                        [129,130,131,132], [6,58], [8,60], [14,66], [30,96],
                        [43,109], [28,80], [21,25,73,77]] {
            var damaged = zip
            for offset in offsets { damaged[offset] = 0xff }
            reject(damaged)
        }
    }
}
