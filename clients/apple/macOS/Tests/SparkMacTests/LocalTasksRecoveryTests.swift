import Foundation
import Testing
@testable import SparkMac

// Store synthetic preferences in the fixture so parent and worker share durable state
// without using the system preference daemon or creating a user preference domain.
private final class RecoveryPreferences: UserDefaults, @unchecked Sendable {
    private let file: URL
    private var values: [String: Any]
    private var dirty = false

    init(_ root: URL) {
        file = root.appendingPathComponent("worker.plist")
        if let bytes = try? Data(contentsOf: file),
           let stored = try? PropertyListSerialization.propertyList(from: bytes, format: nil) as? [String: Any] {
            values = stored
        } else {
            values = [:]
        }
        super.init(suiteName: nil)!
    }

    override func set(_ value: Any?, forKey key: String) {
        values[key] = value
        dirty = true
    }

    override func removeObject(forKey key: String) { set(nil, forKey: key) }
    override func object(forKey key: String) -> Any? { values[key] }
    override func data(forKey key: String) -> Data? { values[key] as? Data }
    override func string(forKey key: String) -> String? { values[key] as? String }
    override func stringArray(forKey key: String) -> [String]? { values[key] as? [String] }
    override func dictionary(forKey key: String) -> [String: Any]? { values[key] as? [String: Any] }
    override func bool(forKey key: String) -> Bool { values[key] as? Bool ?? false }
    override func set(_ value: Bool, forKey key: String) { set(value as Any, forKey: key) }

    override func dictionaryRepresentation() -> [String:Any] { values }
    override func synchronize() -> Bool {
        guard dirty else { return true }
        do {
            let data = try PropertyListSerialization.data(fromPropertyList: values, format: .binary, options: 0)
            try data.write(to: file, options: .atomic)
            dirty = false
            return true
        } catch {
            return false
        }
    }
}

@MainActor struct LocalTasksRecoveryTests {
    private func fixture() throws -> (LibraryLocation,UserDefaults) {
        let root=FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:root.appendingPathComponent("Spark"),withIntermediateDirectories:true)
        return try (LibraryLocation(root),RecoveryPreferences(root))
    }

    @Test func checkpointBeforeNextPublication() async throws {
        let (location,_)=try fixture()
        let library=try await LocalLibrary.load(LocalLibrary.scan(location))
        let feed=Subscription(title:"合成",kind:"信息",url:URL(string:"https://example.invalid/rss")!)
        let entries=["a","b","c"].map{FeedParser.Entry(title:$0,body:"正文",key:$0)}
        var snapshots=[[String]]()
        let rows=try LocalTasks.storeResults(feed,library:library,entries:entries,index:EpisodeIndex(library),checkpoint:{ rows in
            snapshots.append(rows.map(\.title))
            #expect(FileManager.default.fileExists(atPath:location.folder.appendingPathComponent(rows.last!.path).path))
        })
        #expect(snapshots == [["a"],["a","b"],["a","b","c"]])
        #expect(rows.count == 3)
    }

    @Test func missingEpisodeRemainsRetryable() async throws {
        let (location,defaults)=try fixture()
        let jobs=LibraryJobs(location,defaults:defaults)
        let feed=Subscription(title:"合成",kind:"播客",url:URL(string:"https://example.invalid/rss")!,download:true)
        jobs.subscriptions=[feed]
        let library=try await LocalLibrary.load(LocalLibrary.scan(location))
        let item=FeedParser.Entry(title:"下架",key:"a",enclosure:"https://example.invalid/a.wav")
        var row=try #require(LocalTasks.storeResults(feed,library:library,entries:[item],index:EpisodeIndex(library)).first)
        row.error="音频未保存"
        jobs.results[feed.id]=[row]
        jobs.finish(feed,message:"音频未保存",failed:true)
        for entries in [[],[FeedParser.Entry(title:"新增",key:"b")]] {
            await jobs.perform([feed],media:nil,automatic:false,read:{_,_ in entries})
            #expect(defaults.synchronize())
            let reopened=LibraryJobs(location,defaults:RecoveryPreferences(location.folder))
            #expect(reopened.unfinished.map(\.id)==[feed.id])
            #expect(reopened.subscriptions.first?.failed==true)
            #expect(reopened.subscriptions.first?.lastChecked==nil)
            #expect(reopened.subscriptions.first?.result?.contains("重试")==true)
            #expect(reopened.results[feed.id]?.first?.error==row.error)
        }
    }

    @Test func replayOnlyClosedWeeksSinceFirstWake() async throws {
        let (location,defaults)=try fixture()
        let jobs=LibraryJobs(location,defaults:defaults)
        jobs.weekly=true
        try await BackgroundRefresh.configure(true,library:location,defaults:defaults){_ in}
        let calendar=Calendar.current
        let date=try #require(calendar.date(from:DateComponents(year:2026,month:3,day:20)))
        let start=try #require(calendar.dateInterval(of:.weekOfYear,for:date)?.start)
        func week(_ n:Int)->Date {calendar.date(byAdding:.weekOfYear,value:n,to:start)!}
        for n in -1...3 {
            let path="Spark/信息/合成\(n).md"
            try LibraryWriter.write(location,path:path,text:"# 合成\(n)\n\n正文")
            try FileManager.default.setAttributes([.modificationDate:week(n).addingTimeInterval(3600)],ofItemAtPath:location.folder.appendingPathComponent(path).path)
        }
        for (n,count) in [(0,0),(3,3),(3,3)] {
            await jobs.perform([],media:nil,automatic:true,scheduledAt:week(n).addingTimeInterval(7200))
            let library=try await LocalLibrary.load(LocalLibrary.scan(location))
            let reports=library.articles.filter{$0.kind=="报告"}
            #expect(reports.count==count)
            let texts=reports.flatMap{$0.originals.values}
            for i in 0..<count {
                #expect(texts.contains{$0.contains("spark_period_through: \(week(i+1).addingTimeInterval(-1).timeIntervalSince1970)")})
            }
        }
    }
}
