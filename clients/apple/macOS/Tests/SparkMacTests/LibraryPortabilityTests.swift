import Foundation
import Testing
@testable import SparkMac

@MainActor
struct LibraryPortabilityTests {
    @Test func packageContainsOnlyPortableFieldsAndReusesIdentity() throws {
        let fixture = try Fixture()
        let state = try fixture.state(fixture.source)
        let oldLibrary = fixture.source.folder.appendingPathComponent("保留.md")
        let original = Data("# 合成私人正文".utf8)
        try original.write(to: oldLibrary)
        let privateMarker = "SYNTHETIC_PRIVATE_MARKER"
        var publicFeed = feed("https://WWW.swift.org/atom.xml", kind: "播客")
        publicFeed.title = privateMarker
        publicFeed.automatic = true
        publicFeed.download = true
        publicFeed.mediaHost = privateMarker
        publicFeed.legacyGroup = privateMarker
        publicFeed.ignored = [privateMarker]
        publicFeed.lastChecked = Date()
        publicFeed.result = privateMarker
        publicFeed.legacyFolder = privateMarker
        publicFeed.priorURLs = [URL(string: "https://example.org/\(privateMarker)")!]
        publicFeed.skipShorts = true
        state.jobs.subscriptions = [
            publicFeed, feed("https://example.org/feed?signature=fake"), feed("https://m7q2.example.org/feed")
        ]
        state.preferences.set(privateMarker, forKey: "synthetic-model-setting")

        let preview = try state.prepareExport()
        #expect(state.identity == nil)
        #expect(preview.definitions.map(\.address) == ["https://www.swift.org/atom.xml"])
        #expect(preview.omitted == 2)
        let result = try state.export(preview, confirmed: Set(preview.definitions), to: fixture.output)
        let package = try LibraryLocation(result)
        let imported = try LibraryPortability.read(package)
        #expect(imported.identity == preview.identity)
        #expect(imported.definitions == preview.definitions)
        #expect(state.identity == preview.identity.uuid)
        let nextWindow = try fixture.state(fixture.source, preferences: state.preferences)
        #expect(try nextWindow.prepareExport().identity == preview.identity)

        let spark = result.appendingPathComponent(".spark")
        let subscriptions = spark.appendingPathComponent("subscriptions")
        let fm = FileManager.default
        #expect(try fm.contentsOfDirectory(atPath: result.path) == [".spark"])
        #expect(Set(try fm.contentsOfDirectory(atPath: spark.path)) == ["library.json", "subscriptions"])
        #expect(try fm.contentsOfDirectory(atPath: subscriptions.path) == ["definitions.json"])
        let data = try Data(contentsOf: subscriptions.appendingPathComponent("definitions.json"))
        let definitions = try #require(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        let first = try #require(definitions.first)
        #expect(Set(first.keys) == ["kind", "address", "format", "skipShorts"])
        #expect(!String(decoding: data, as: UTF8.self).contains(privateMarker))
        #expect(!String(decoding: data, as: UTF8.self).contains("m7q2"))
        #expect(try Data(contentsOf: oldLibrary) == original)
        #expect(try fm.contentsOfDirectory(atPath: fixture.source.folder.path) == ["保留.md"])
    }

    @Test func exportWritesOnlyIndividuallyConfirmedDefinitions() throws {
        let fixture = try Fixture()
        let state = try fixture.state(fixture.source)
        state.jobs.subscriptions = [feed("https://example.org/feed"), feed("https://example.org/rss.xml")]
        let preview = try state.prepareExport()
        #expect(preview.definitions.count == 2)
        let identityOnly = try state.export(preview, confirmed: [], to: fixture.output)
        #expect(try LibraryPortability.read(LibraryLocation(identityOnly)).definitions.isEmpty)

        let approved = try #require(preview.definitions.first)
        let selective = try state.export(preview, confirmed: [approved], to: fixture.output)
        #expect(try LibraryPortability.read(LibraryLocation(selective)).definitions == [approved])

        let unreviewed = try #require(LibraryPortability.exportContents(
            uuid: preview.identity.uuid, subscriptions: [feed("https://example.org/blog/feed/")]
        ).definitions.first)
        #expect(throws: LibraryWriter.Failure.self) {
            _ = try state.export(preview, confirmed: [approved, unreviewed], to: fixture.output)
        }
        let excluded = LibraryPortability.Definition(
            kind: approved.kind, address: "https://m7q2.example.org/feed", format: approved.format, skipShorts: nil
        )
        let invalidDraft = LibraryPortability.Contents(identity: preview.identity, definitions: [excluded], omitted: 0)
        #expect(throws: LibraryWriter.Failure.self) {
            _ = try LibraryPortability.write(invalidDraft, confirmed: [excluded], from: fixture.source, to: fixture.output)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.output.folder.path).count == 2)
    }

    @Test func bothDirectionsRejectSensitiveAddresses() throws {
        let rejected = [
            "http://example.org/feed", "file:///tmp/feed", "https://example.org/feed?",
            "https://example.org/feed?x=y", "https://example.org/feed#fragment",
            "https://name:password@example.org/feed", "https://example.org/feed;session=test",
            "https://example.org/%2574oken", "https://example.org/a/../feed",
            "https://example.org//feed", "https://example.org:8443/feed",
            "https://127.0.0.1/feed", "https://[::1]/feed", "https://feeds.internal/rss",
            "https://127-0-0-1.nip.io/rss", "https://private.example.org/rss",
            "https://example.org/auth/feed", "https://example.org/token123/feed",
            "https://example.org/rss/sk_fakeSynthetic", "https://example.org/rss/748f32b9ae74c17e",
            "https://example.org/rss/0123abcd-9876-4321-8765-abcdefabcdef",
            "https://example.org/rss/aAbBxXwW3Q4R5Y6Z",
            "https://m7q2v9x4k8p3.example.com/feed", "https://example.com/rss/m7q2v9x4k8p3",
            "https://m7q2.example.org/feed", "https://qxvz.example.org/feed",
            "https://www.m7q2.example.org/feed", "https://news.example.org/feed",
            "https://m7q2.co.uk/feed", "https://m7q2.github.io/feed",
            "https://m7q2.www.swift.org/atom.xml", "https://www.swift.org.example.com/atom.xml",
            "https://feeds.npr.org/510290/podcast.xml",
            "https://example.com/p/a7b9c2d4", "https://example.org/a7b9c2d4/feed",
            "https://example.org/rss/demo", "https://example.org/custom/feed.xml",
            "https://example.org/public-feed.atom", "https://example.org/blog",
            "https://example.org/", "https://example.org", "https://example.org/Feed",
            "https://example.org/feed/../rss", "https://example.org/%66eed"
        ]
        let allowed = ["https://example.org/feed", "https://example.org/rss.xml",
                       "https://example.org/blog/feed/", "https://example.org/feeds/atom.xml",
                       "https://www.swift.org/atom.xml", "https://news.ycombinator.com/rss",
                       "https://feeds.bbci.co.uk/news/rss.xml", "https://feeds.npr.org/510289/podcast.xml"]
        let draft = LibraryPortability.exportContents(uuid: UUID(), subscriptions: (rejected + allowed).map { feed($0) })
        #expect(draft.definitions.map(\.address) == allowed)
        #expect(draft.omitted == rejected.count)
        let fixture = try Fixture()
        let package = try fixture.untrustedPackage(identity: draft.identity, rows: (rejected + allowed).map {
            ["kind": "信息", "address": $0, "format": "atom", "automatic": true, "download": true,
             "legacyFolder": "../../outside", "apiKey": "synthetic"]
        })
        let contents = try LibraryPortability.read(package)
        #expect(contents.omitted == rejected.count)
        #expect(contents.definitions.map(\.address) == allowed)
        let target = try fixture.state(fixture.target)
        let plan = try target.plan(contents)
        try target.apply(contents, plan: plan, from: package)
        let row = try #require(target.jobs.subscriptions.first)
        #expect(row.automatic == false)
        #expect(row.download == false)
        #expect(row.legacyFolder == nil)
        #expect(row.mediaHost == nil)
    }

    @Test func previewMergePreservesExistingRowsAndPortableIdentity() throws {
        let fixture = try Fixture()
        let source = try fixture.state(fixture.source)
        source.jobs.subscriptions = [feed("https://example.org/blog/rss.xml"), feed("https://example.org/podcast/feed")]
        let draft = try source.prepareExport()
        let package = try LibraryLocation(source.export(draft, confirmed: Set(draft.definitions), to: fixture.output))
        let contents = try LibraryPortability.read(package)
        let target = try fixture.state(fixture.target)
        var existing = feed("https://example.org/rss.xml")
        existing.priorURLs = [URL(string: "https://EXAMPLE.org/blog/rss.xml")!]
        existing.automatic = true
        existing.download = true
        existing.ignored = ["synthetic-history"]
        target.jobs.subscriptions = [existing]
        let preview = try target.plan(contents)
        #expect(preview.duplicates == 1)
        #expect(preview.additions.map(\.address) == ["https://example.org/podcast/feed"])
        #expect(target.identity == nil)
        #expect(target.jobs.subscriptions == [existing])

        let otherWindow = try fixture.state(fixture.target, preferences: target.preferences)
        let concurrent = feed("https://example.org/atom.xml")
        otherWindow.jobs.subscriptions.append(concurrent)
        try target.apply(contents, plan: preview, from: package)
        #expect(Array(target.jobs.subscriptions.dropLast()) == [existing, concurrent])
        let added = try #require(target.jobs.subscriptions.last)
        #expect(added.id != source.jobs.subscriptions.last?.id)
        #expect(added.url.absoluteString == "https://example.org/podcast/feed")
        #expect(added.automatic == false && added.download == false)
        #expect(target.identity == contents.identity.uuid)
        #expect(try target.plan(contents).canApply == false)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.target.folder.path).isEmpty)

        let otherIdentity = UUID()
        let other = try fixture.untrustedPackage(identity: .init(otherIdentity), rows: [])
        #expect(try target.plan(LibraryPortability.read(other)).adoptIdentity == nil)
        #expect(try target.prepareExport().identity.uuid == contents.identity.uuid)
    }

    @Test func stalePreviewCannotReplaceOtherWindowEditsOrUseChangedPackage() throws {
        let fixture = try Fixture()
        let source = try fixture.state(fixture.source)
        source.jobs.subscriptions = [feed("https://example.org/news/rss")]
        let draft = try source.prepareExport()
        let url = try source.export(draft, confirmed: Set(draft.definitions), to: fixture.output)
        let package = try LibraryLocation(url)
        let contents = try LibraryPortability.read(package)
        let target = try fixture.state(fixture.target)
        let stale = try target.plan(contents)
        let other = try fixture.state(fixture.target, preferences: target.preferences)
        var existing = feed("https://example.org/news/rss")
        existing.automatic = true
        other.jobs.subscriptions = [existing]
        #expect(throws: LibraryWriter.Failure.self) { try target.apply(contents, plan: stale, from: package) }
        #expect(target.identity == nil)

        let current = try target.plan(contents)
        #expect(current.duplicates == 1)
        let list = url.appendingPathComponent(".spark/subscriptions/definitions.json")
        try Data("[]".utf8).write(to: list)
        #expect(throws: LibraryWriter.Failure.self) { try target.apply(contents, plan: current, from: package) }
        #expect(target.identity == nil)
        #expect(try fixture.state(fixture.target, preferences: target.preferences).jobs.subscriptions == [existing])
    }

    @Test func noTraversalOrOverwrite() throws {
        let fixture = try Fixture()
        let inside = try fixture.directory("内部", in: fixture.source.folder)
        let draft = LibraryPortability.exportContents(uuid: UUID(), subscriptions: [])
        #expect(throws: LibraryWriter.Failure.self) {
            _ = try LibraryPortability.write(draft, confirmed: [], from: fixture.source, to: inside)
        }
        let packageID = UUID()
        let fm = FileManager.default
        let existing = fixture.output.folder.appendingPathComponent("Spark 资料库迁移-\(packageID.uuidString)")
        let outside = fixture.root.folder.appendingPathComponent("outside.json")
        let marker = Data("合成外部文件".utf8)
        try marker.write(to: outside)
        try fm.createSymbolicLink(at: existing, withDestinationURL: outside)
        #expect(throws: LibraryWriter.Failure.self) {
            _ = try LibraryPortability.write(draft, confirmed: [], from: fixture.source, to: fixture.output,
                                             packageID: packageID)
        }
        #expect(try fm.contentsOfDirectory(atPath: fixture.output.folder.path) == [existing.lastPathComponent])
        #expect(try Data(contentsOf: outside) == marker)
        #expect(try fm.contentsOfDirectory(atPath: inside.folder.path).isEmpty)

        let package = try fixture.directory("伪造迁移包", in: fixture.root.folder)
        let other = try fixture.untrustedPackage(identity: draft.identity, rows: [])
        try fm.createSymbolicLink(at: package.folder.appendingPathComponent(".spark"),
                                  withDestinationURL: other.folder.appendingPathComponent(".spark"))
        #expect(throws: LibraryWriter.Failure.self) { _ = try LibraryPortability.read(package) }
        let linked = try fixture.directory("硬链接迁移包", in: fixture.root.folder)
        let spark = linked.folder.appendingPathComponent(".spark")
        let definitions = spark.appendingPathComponent("subscriptions")
        try fm.createDirectory(at: definitions, withIntermediateDirectories: true)
        try fm.linkItem(at: other.folder.appendingPathComponent(".spark/library.json"),
                        to: spark.appendingPathComponent("library.json"))
        try Data("[]".utf8).write(to: definitions.appendingPathComponent("definitions.json"))
        #expect(throws: LibraryIssue.self) { _ = try LibraryPortability.read(linked) }
    }

    @Test func standardBackupStillExcludesMigrationMetadata() async throws {
        let fixture = try Fixture()
        try Data("# 合成正文".utf8).write(to: fixture.source.folder.appendingPathComponent("资料.md"))
        let definitions = fixture.source.folder.appendingPathComponent(".spark/subscriptions")
        try FileManager.default.createDirectory(at: definitions, withIntermediateDirectories: true)
        try Data("[]".utf8).write(to: definitions.appendingPathComponent("definitions.json"))
        try JSONEncoder().encode(LibraryPortability.Identity(UUID())).write(
            to: fixture.source.folder.appendingPathComponent(".spark/library.json"))
        let state = try fixture.state(fixture.source)
        state.jobs.subscriptions = [feed("https://example.org/feed")]
        let request = PrivacyBackupRequest(active: fixture.source, backup: nil, destination: fixture.output)
        let copy = try await request.transfer(defaults: state.preferences)
        let manifest = copy.location.folder.appendingPathComponent(LibraryBackup.manifest)
        let catalog = try JSONDecoder().decode(LibraryBackup.Catalog.self, from: Data(contentsOf: manifest))
        #expect(Set(catalog.checksums.keys) == ["资料.md"])
        #expect(!FileManager.default.fileExists(atPath: copy.location.folder.appendingPathComponent(".spark").path))
    }

    private func feed(_ address: String, kind: String = "信息") -> Subscription {
        Subscription(title: "合成订阅", kind: kind, url: URL(string: address)!, format: "rss")
    }

    private struct Fixture {
        let root: LibraryLocation
        let source: LibraryLocation
        let target: LibraryLocation
        let output: LibraryLocation

        init() throws {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SparkPortability-\(UUID())")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            root = try LibraryLocation(folder)
            source = try Self.makeDirectory("源库", in: root.folder)
            target = try Self.makeDirectory("目标库", in: root.folder)
            output = try Self.makeDirectory("存放位置", in: root.folder)
        }

        @MainActor
        func state(_ location: LibraryLocation, preferences: UserDefaults? = nil) throws -> LibraryPortabilityState {
            let store = try #require(preferences ?? UserDefaults(suiteName: testSuite("SparkPortability-\(UUID())")))
            let jobs = LibraryJobs(location, defaults: store)
            return LibraryPortabilityState(location: location, jobs: jobs, preferences: store)
        }

        func directory(_ name: String, in parent: URL) throws -> LibraryLocation {
            try Self.makeDirectory(name, in: parent)
        }

        private static func makeDirectory(_ name: String, in parent: URL) throws -> LibraryLocation {
            let folder = parent.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            return try LibraryLocation(folder)
        }

        func untrustedPackage(identity: LibraryPortability.Identity, rows: [[String: Any]]) throws -> LibraryLocation {
            let location = try directory("合成迁移包-\(UUID())", in: root.folder)
            let definitions = location.folder.appendingPathComponent(".spark/subscriptions")
            try FileManager.default.createDirectory(at: definitions, withIntermediateDirectories: true)
            try JSONEncoder().encode(identity).write(to: location.folder.appendingPathComponent(".spark/library.json"))
            try JSONSerialization.data(withJSONObject: rows).write(to: definitions.appendingPathComponent("definitions.json"))
            return location
        }
    }
}
