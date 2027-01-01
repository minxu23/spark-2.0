import Foundation
import Testing
@testable import SparkCore

/// The rules in `contracts/formats/material.json`, which Team and Cloud have to keep too.
struct MaterialTests {
    private struct Contract: Decodable {
        struct Item: Decodable {
            let id, revision: String, title: String?, health: MaterialHealth?, permission: MaterialPermission?
            var entry: MaterialDirectory.Entry {
                .init(.init(id: id, local: "local:" + id, title: title ?? "题目", kind: "剪藏", materialClass: nil, paths: [id + ".md"],
                            permission: permission ?? .cloudModel, health: health ?? .normal, revision: revision), stamp: revision + (title ?? ""))
            }
        }
        struct Case: Decodable { let name: String, before, between: [Item]?, now: [Item], changes: [String] }
        let permissions, health, changes: [String], page: MaterialChanges, result: MaterialResult, directory: [Case]
    }

    private let root = FileManager.default.temporaryDirectory.appending(path: "SparkMaterial-" + UUID().uuidString)
    private let contract: Contract

    init() throws {
        let repository = URL(filePath: #filePath).pathComponents.dropLast(6).joined(separator: "/")
        contract = try JSONDecoder().decode(Contract.self, from: Data(contentsOf: URL(filePath: repository + "/contracts/formats/material.json")))
    }

    private func item(_ id: String, _ revision: String = "r") -> MaterialDirectory.Entry {
        .init(.init(id: id, local: id, title: id, kind: "剪藏", materialClass: nil, paths: [], permission: .cloudModel, health: .normal, revision: revision), stamp: revision)
    }

    @Test func words() {
        #expect(contract.permissions == MaterialPermission.allCases.map(\.rawValue))
        #expect(contract.health == MaterialHealth.allCases.map(\.rawValue))
        #expect(contract.changes == MaterialChange.Kind.allCases.map(\.rawValue))
        #expect(contract.page.next.sequence == 2 && contract.page.changes[1].revision == nil)
        #expect(contract.result.sources == [.init(material: "a", revision: "r1")])
    }

    @Test func directory() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        for (number, one) in contract.directory.enumerated() {
            let directory = MaterialDirectory(root.appending(path: "\(number).sqlite3"))
            if let before = one.before { try directory.update(before.map(\.entry)) }
            let start = try directory.changes(after: nil).next
            if let between = one.between { try directory.update(between.map(\.entry)) }
            try directory.update(one.now.map(\.entry))
            let page = try directory.changes(after: start)
            #expect(page.changes.map { $0.material + " " + $0.kind.rawValue } == one.changes, "\(one.name)")
            #expect(try directory.entries().values.map(\.material).sorted { $0.id < $1.id } == one.now.map(\.entry.material).sorted { $0.id < $1.id }, "\(one.name)")
            #expect(try directory.update(one.now.map(\.entry)).isEmpty, "\(one.name)")
        }
    }

    @Test func places() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "a.sqlite3"), directory = MaterialDirectory(file)
        try directory.update([])
        let start = try directory.changes(after: nil).next
        try directory.update(["a", "b", "c"].map { item($0) })
        let first = try directory.changes(after: start, limit: 2)
        #expect(first.changes.map(\.material) == ["a", "b"] && first.hasMore)
        let second = try directory.changes(after: first.next, limit: 2)
        #expect(second.changes.map(\.material) == ["c"] && !second.hasMore)
        #expect(try directory.changes(after: second.next).changes.isEmpty)
        // Made anew, it says so to everybody who had read the old one.
        try Data("damaged, and long enough to be no database at all".utf8).write(to: file)
        #expect(try directory.changes(after: second.next).isReset)
        #expect(try directory.entries().isEmpty)
        #expect(try directory.update([item("a")]).isEmpty)
    }

    @Test func twoOfOneNameAreRefused() {
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(throws: (any Error).self) { try MaterialDirectory(root.appending(path: "a.sqlite3")).update([item("a"), item("a", "s")]) }
    }

    @Test func recordsAreFollowedButNotIntoNothing() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mirror = RecordMirror(root.appending(path: "r.sqlite3"))
        #expect(try mirror.follow([".flags": Data("1".utf8), ".annotations.a": Data()]) == 2)
        #expect(try mirror.follow([".flags": Data("2".utf8)]) == 2)
        #expect(throws: RecordMirror.Refusal.self) { try mirror.follow([:]) }
        #expect(try mirror.records() == [".flags": Data("2".utf8)])
    }

    @Test func whatWasThereBeforeAGreatLossIsKept() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "r.sqlite3"), mirror = RecordMirror(file), much = Data(repeating: 7, count: 100)
        func aside() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.contains(".before-") }.sorted() }
        try mirror.follow(["": much, ".annotations.a": much, ".bindings": much])
        try mirror.follow(["": much, ".bindings": much + much])
        #expect(try aside().isEmpty)
        // Started anew with nothing but a little.
        try mirror.follow(["": Data("[]".utf8), ".bindings": much + much], at: Date(timeIntervalSince1970: 1000))
        let name = try #require(aside().first)
        #expect(try RecordMirror(root.appending(path: name)).records()[""] == much)
        #expect(try mirror.records()[""] == Data("[]".utf8))

        try Data(repeating: 1, count: 5000).write(to: file)
        try mirror.follow(["": much])
        #expect(try mirror.records() == ["": much])
    }
}
