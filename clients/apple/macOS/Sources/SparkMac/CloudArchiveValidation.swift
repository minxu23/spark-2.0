import Foundation

extension CloudArchive {
    // Only the contiguous, single-disk ZIP_STORED layout produced by account.export.
    func verifyEntries(_ data: Data) throws {
        let invalid = ServiceConnection.Failure(code: 400)
        guard (22...8 * 1024 * 1024).contains(data.count),
              (0...1000).contains(documents), (0...(1000 - documents)).contains(programs)
        else { throw invalid }

        let bytes = Array(data)
        // Callers establish the entire fixed header fits before reading fields.
        func word(_ i: Int) -> Int { Int(bytes[i]) | (Int(bytes[i + 1]) << 8) }
        func long(_ i: Int) -> Int { word(i) | (word(i + 2) << 16) }

        let end = bytes.count - 22
        let count = documents + programs
        let directory = long(end + 16)
        guard long(end) == 0x06054b50, long(end + 4) == 0,
              word(end + 8) == count, word(end + 10) == count,
              directory <= end, long(end + 12) == end - directory,
              word(end + 20) == 0 else { throw invalid }

        var central = directory
        var local = 0
        for index in 0..<count {
            let document = index < documents
            let number = index + 1 - (document ? 0 : documents)
            let folder = document ? "documents" : "programs"
            let name = Array((folder + String(format: "/%04d.md", number)).utf8)
            let next = central + 46 + name.count
            let payload = local + 30 + name.count
            guard next <= end, payload <= directory,
                  long(central) == 0x02014b50, long(local) == 0x04034b50,
                  word(central + 6) == 20, long(central + 8) == 0,
                  word(central + 28) == name.count, long(central + 30) == 0,
                  word(central + 34) == 0, long(central + 42) == local,
                  bytes[(central + 46)..<next].elementsEqual(name),
                  bytes[(local + 30)..<payload].elementsEqual(name),
                  bytes[(local + 4)..<(local + 30)].elementsEqual(bytes[(central + 6)..<(central + 32)])
            else { throw invalid }

            // Reject DOS directories and Unix special files, including symbolic links.
            let kind = word(central + 40) & 0xf000
            let size = long(central + 20)
            guard word(central + 38) & 0x18 == 0, kind == 0 || kind == 0x8000,
                  size == long(central + 24), size <= directory - payload
            else { throw invalid }
            local = payload + size
            var crc = UInt32.max
            for byte in bytes[payload..<local] {
                crc = (crc >> 8) ^ Self.archiveCRC[Int(UInt8(truncatingIfNeeded: crc) ^ byte)]
            }
            guard Int(~crc) == long(central + 16) else { throw invalid }
            central = next
        }
        guard local == directory, central == end else { throw invalid }
    }

    private static let archiveCRC: [UInt32] = (0..<256).map { value in
        var crc = UInt32(value)
        for _ in 0..<8 {
            crc = (crc >> 1) ^ (crc & 1 == 0 ? 0 : 0xedb88320)
        }
        return crc
    }
}
