import Foundation
import SparkCore
import SparkMobile
import Testing
@testable import SparkMac

/// What a phone hands to the research projects of the Mac's library.
struct PersonalStudiesTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("spark-studies-" + UUID().uuidString, isDirectory: true)

    private func files() throws -> InvestmentFiles {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return InvestmentFiles(try LibraryLocation(root), prefix: "")
    }

    private func line(_ commit: InvestmentCommit) throws -> String { String(decoding: try JSONEncoder().encode(commit), as: UTF8.self) }

    @Test func aProjectOfAPhoneArrivesAndIsAddedToOnlyOnce() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let files = try files(), info = InvestmentInfo(kind: "security", lead: "local", seq: 1, data: ["name": "手机项目", "timezone": "UTC"])
        let start = try line(InvestmentCommit(at: 1, items: [.init(project: info)]))
        // Without the line that describes it, nothing is made.
        #expect(throws: InvestmentProblem.self) { try files.receiveStudy("phone-1", lines: [line(InvestmentCommit(at: 2, items: []))]) }
        #expect(try files.studies().isEmpty)
        try files.receiveStudy("phone-1", lines: [start])
        try files.receiveStudy("phone-1", lines: [start])
        let studies = try files.studies()
        #expect(studies.map(\.id) == ["phone-1"] && studies[0].lines.count == 1)
        #expect(try files.load("phone-1").project.info.name == "手机项目")
        #expect(try files.studyLines("phone-1", Set(studies[0].lines.keys)) == [start])
        #expect(throws: InvestmentProblem.self) { try files.receiveStudy("../外面", lines: [start]) }
    }

    @Test func aTextThatNothingQuotesIsNotKept() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let files = try files(), info = InvestmentInfo(kind: "security", lead: "local", seq: 1, data: ["name": "项目", "timezone": "UTC"])
        try files.receiveStudy("phone-2", lines: [line(InvestmentCommit(at: 1, items: [.init(project: info)]))])
        try files.receiveStudy("phone-2", text: Data("没有人引用".utf8))
        #expect(files.text("phone-2", InvestmentText.digest("没有人引用")) == nil)
    }
}
