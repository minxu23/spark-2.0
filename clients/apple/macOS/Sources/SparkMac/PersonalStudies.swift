import Darwin
import Foundation
import SparkCore
import SparkMobile

/// What a phone of the same person asks about the research projects of this library, and hands to it.
extension InvestmentFiles {
    private static let phoneDigest = 64

    /// Every project that can be read, by the lines of all its logs.
    func studies() throws -> [MacShare.Studies.Project] {
        try list().folders.map { folder in
            let lines = try logLines(folder.id)
            let texts = folder.project.materials.values.filter(\.available).map(\.digest).filter { text(folder.id, $0) != nil }
            return .init(id: folder.id, lines: Dictionary(lines.map { ($0.id, ResearchLog.mark($0.line)) }) { first, _ in first }, texts: Set(texts).sorted())
        }
    }

    /// The lines with these ids, in the order of the logs, up to about what one answer should hold.
    func studyLines(_ id: String, _ wanted: Set<String>) throws -> [String] {
        try logLines(id).filter { wanted.contains($0.id) }.map { String(decoding: $0.line, as: UTF8.self) }
    }

    private func logLines(_ id: String) throws -> [(id: String, line: Data)] {
        try Self.requireName(id)
        let directory = try openStudy(id)
        defer { try? directory.close() }
        var seen = Set<String>()
        return try logNames(id).flatMap { ResearchLog.lines(try LibraryWriter.read(directory.fileDescriptor, $0, limit: Self.logBytes)) }
            .filter { seen.insert($0.id).inserted }
    }

    /// Adds the lines that no log of the project has. Nothing that is here is changed.
    func receiveStudy(_ id: String, lines: [String]) throws {
        try Self.requireName(id)
        let incoming = lines.map { Data($0.utf8) }.filter { !$0.contains(0x0A) && ResearchLog.id(of: $0) != nil }
        guard !incoming.isEmpty else { return }
        let new = try? logNames(id)
        // A new project begins with the line that describes it, or no page could show it.
        if new?.isEmpty != false {
            let commits = incoming.compactMap { try? JSONDecoder().decode(InvestmentCommit.self, from: $0) }
            guard InvestmentProject(id: id, commits: commits) != nil else { throw InvestmentProblem(400, "invalid_request") }
        }
        let directory = try openStudy(id, create: true)
        defer { try? directory.close() }
        let file = try openLog(directory, flags: O_CREAT)
        defer { try? file.close() }
        try lock(file)
        guard LibraryWriter.ownsStage(directory.fileDescriptor, Self.log, file: file.fileDescriptor) else { throw LibraryIssue.changed }
        var known = Set(try logLines(id).map(\.id))
        let data = try LibraryWriter.read(directory.fileDescriptor, Self.log, limit: Self.logBytes)
        var torn = data.last.map { $0 != 0x0A } ?? false
        for line in incoming {
            guard let commit = ResearchLog.id(of: line), known.insert(commit).inserted else { continue }
            try append(line: line, to: file, torn: torn)
            torn = false
        }
    }

    /// Keeps a text that a material of the project quotes and that is not withdrawn.
    func receiveStudy(_ id: String, text: Data) throws {
        try Self.requireName(id)
        guard text.count <= InvestmentLimits.textBytes, let words = String(data: text, encoding: .utf8) else { throw InvestmentProblem(400, "invalid_request") }
        let folder = try load(id)
        let digest = InvestmentText.digest(words)
        // Withdrawn meanwhile, or not yet there.
        guard folder.project.materials.values.contains(where: { $0.available && $0.digest == digest }) else { return }
        try keep(words, of: folder.project)
    }

    static func requireName(_ id: String) throws {
        guard !id.isEmpty, id.utf8.count <= 200, !id.contains("/"), !id.contains("\0"), !id.hasPrefix("."), !LocalLibrary.excluded(id) else {
            throw InvestmentProblem(400, "invalid_request")
        }
    }
}
