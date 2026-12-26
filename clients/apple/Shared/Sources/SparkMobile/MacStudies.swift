import Foundation
import SparkCore

/// The research projects of this phone and of the person's own Mac are kept alike.
///
/// Each side hands over the lines of the log that the other lacks, so nothing is written over. A record that both changed
/// is kept twice, and either side asks the person which one counts.
extension MacSync {
    func studies(_ client: MacClient) async throws {
        let theirs: MacShare.Studies
        do { theirs = try await client.call(MacShare.Operation.research.rawValue, [:]) } catch ReadingProblem.refused(404, _) {
            // An older Spark on the Mac. The projects stay here until it is updated.
            return
        }
        let store = library.studies, name = contents.library
        guard !name.isEmpty else { return }
        var mine = try await store.held()
        let known = await store.synced(with: name)
        let there = Dictionary(theirs.projects.map { (PhoneResearch.name(ofMac: $0.id), $0) }) { first, _ in first }
        var brought = false
        for id in Set(there.keys).union(mine.keys).sorted() {
            try Task.checkCancellation()
            // Taken away on the Mac, or it belongs to another library. It stays on the phone.
            if there[id] == nil, known.contains(id) || PhoneResearch.isFromMac(id) { continue }
            let other = there[id], macName = other?.id ?? PhoneResearch.macName(id)
            do {
                let have = Dictionary((mine[id]?.lines ?? []).map { ($0.id, ResearchLog.mark($0.line)) }) { first, _ in first }
                let wanted = (other?.lines ?? [:]).filter { have[$0.key] != $0.value }.map(\.key).sorted()
                if !wanted.isEmpty {
                    let part: MacShare.StudyPart = try await client.call(MacShare.Operation.researchGet.rawValue, ["id": macName, "lines": wanted])
                    try await store.receive(id, lines: part.lines.map { Data($0.utf8) }, onMac: Set((other?.lines ?? [:]).keys))
                    brought = true
                }
                var batch = [String](), size = 0
                func hand() async throws {
                    guard !batch.isEmpty else { return }
                    let _: MacShare.StudyPart = try await client.call(MacShare.Operation.researchPut.rawValue, ["id": macName, "lines": batch])
                    (batch, size) = ([], 0)
                }
                for one in mine[id]?.lines ?? [] where other?.lines[one.id] == nil {
                    if size + one.line.count > MacShare.studyBatch { try await hand() }
                    batch.append(String(decoding: one.line, as: UTF8.self))
                    size += one.line.count
                }
                try await hand()
                // Texts after the lines, which say whether a text is still wanted.
                if other != nil || mine[id] != nil { mine[id] = try? await store.held(id) }
                let here = mine[id]?.texts ?? [], far = Set(other?.texts ?? [])
                for digest in far.subtracting(here).sorted() {
                    let part: MacShare.StudyPart = try await client.call(MacShare.Operation.researchGet.rawValue, ["id": macName, "text": digest])
                    if let text = part.text { try await store.receive(id, text: text); brought = true }
                }
                for digest in here.subtracting(far).sorted() {
                    guard let text = await store.textData(id, digest) else { continue }
                    let _: MacShare.StudyPart = try await client.call(MacShare.Operation.researchPut.rawValue, ["id": macName, "text": text.base64EncodedString()])
                }
                if mine[id] != nil { try await store.remember(id, in: name) }
            } catch let ReadingProblem.refused(status, _) where [400, 404, 409, 413].contains(status) {
                // The trouble lies in this one project, and the others go on.
                continue
            }
        }
        if brought { await session?.studies.phoneChanged() }
    }
}
