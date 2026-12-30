import Foundation
import Testing
@testable import SparkMac

/// Manual benchmark. Requires an isolated copy, never falls back to a live library.
/// Produce ranks and counts only. Never use a gold identifier to make a query.
struct BrainSnapshotTests {
    private struct Probe:Decodable {
        let prompts:[String]
        let targets:[String]
    }
    private struct Result:Encodable {
        let ranks:[[Int]]
        let admission:[String]
        let swiftMS:[Int]
        let sqliteMS:Int
        let scanned, visible, indexed, windows, peakBytes:Int
    }
    @Test(.enabled(if:ProcessInfo.processInfo.environment["SPARK_BRAIN_BENCH_DIR"] != nil))
    func offlineRankComparison() async throws {
        let dir = try #require(ProcessInfo.processInfo.environment["SPARK_BRAIN_BENCH_DIR"])
        let root = URL(fileURLWithPath:dir).resolvingSymlinksInPath()
        let copy = root.appending(path:"vault").resolvingSymlinksInPath()
        guard root.path.hasPrefix(URL(fileURLWithPath:"/private/tmp").resolvingSymlinksInPath().path+"/"),copy.deletingLastPathComponent().path == root.path else {
            throw CocoaError(.fileReadNoPermission)
        }
        let data = try Data(contentsOf:root.appending(path:"benchmark.json"))
        let probes = try JSONDecoder().decode([Probe].self,from:data)
        let snap = try await ResearchIndex.vaultSnapshot(LibraryLocation(copy),excluding:[])
        let index = try await ResearchIndex.build(snap.items,inspection:snap.coverage.inspection)
        let started = Date()
        let fts = try index.shadow(probes.flatMap(\.prompts))
        let sqliteMS = Int(-started.timeIntervalSinceNow*1000)
        var offset = 0, results = [Result]()
        for probe in probes {
            var base = [[ResearchIndex.Hit]](), elapsed = [Int]()
            for prompt in probe.prompts {
                let begin = Date()
                base.append(try await index.search(prompt))
                elapsed.append(Int(-begin.timeIntervalSinceNow*1000))
            }
            let sql = Array(fts[offset..<(offset+base.count)])
            offset += base.count
            let variants = base + [ResearchIndex.fuse(base),ResearchIndex.fuse(base+sql)] + sql
                + [ResearchIndex.interleave(base),ResearchIndex.interleave(base+sql)]
            let admission = probe.targets.map { target -> String in
                for segment in index.segments {
                    if let i = segment.items.firstIndex(where:{ $0.documents.contains(where:{ $0.path == target }) }) {
                        return segment.first[i] == nil ? "empty" : "indexed"
                    }
                }
                return snap.items.contains(where:{ $0.documents.contains(where:{ $0.path == target }) }) ? "filtered" : "notLoaded"
            }
            var usage = rusage()
            _ = getrusage(RUSAGE_SELF,&usage)
            let ranks = probe.targets.map { target in
                variants.map { hits in
                    (hits.firstIndex(where:{ $0.article.documents.contains(where:{ $0.path == target }) }) ?? -1)+1
                }
            }
            results.append(Result(ranks:ranks,admission:admission,swiftMS:elapsed,sqliteMS:sqliteMS,
                scanned:snap.coverage.scanned,visible:snap.items.count,indexed:index.stats.documents,
                windows:index.stats.passages,peakBytes:Int(usage.ru_maxrss)))
        }
        try JSONEncoder().encode(results).write(to:root.appending(path:"benchmark-results.json"),options:.atomic)
    }
}
