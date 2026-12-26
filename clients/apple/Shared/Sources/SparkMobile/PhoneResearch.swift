import Foundation
import SparkCore

/// The research projects that live on this phone. No service is needed for them.
///
/// It answers the requests about research as a service does, so the pages and the rules of writing are the same.
/// Each project is a folder with a log of commits and the frozen texts it quotes, in the format of the Mac's library
/// (`InvestmentFiles`), so that a later sync only has to hand lines and texts over.
public actor PhoneResearch {
    /// Ids of projects that were made here start with this. Everything else belongs to a service.
    public static let prefix = "phone-"
    /// Who is meant by the person of this phone, as the Mac names the person of its own library.
    public static let member = "local"

    static let log = "项目.jsonl"
    static let texts = "原文"
    private static let logBytes = 128 * 1024 * 1024

    private let root: URL
    private let now: @Sendable () -> Int

    public init(_ root: URL, now: @escaping @Sendable () -> Int = { Int(Date().timeIntervalSince1970) }) {
        (self.root, self.now) = (root, now)
    }

    // MARK: With the person's own Mac

    private static let brought = "phone-mac-"

    /// The name of the folder on the Mac. A project made here keeps its name there.
    public static func macName(_ id: String) -> String { id.hasPrefix(brought) ? String(id.dropFirst(brought.count)) : id }
    /// The id here of a project of the Mac.
    public static func name(ofMac id: String) -> String { id.hasPrefix(prefix) && !id.hasPrefix(brought) ? id : brought + id }
    /// Whether it came from a Mac, and so goes back only to a library that has had it.
    static func isFromMac(_ id: String) -> Bool { id.hasPrefix(brought) }

    struct Held: Sendable {
        var lines: [(id: String, line: Data)] = []
        var texts = Set<String>()
    }

    /// Every project here by its id, with its lines in order and the digests of its texts.
    func held() throws -> [String: Held] {
        try Dictionary(uniqueKeysWithValues: names().map { ($0, try held($0)) })
    }

    func held(_ id: String) throws -> Held {
        let data = try Data(contentsOf: folder(id).appending(path: Self.log))
        let texts = (try? FileManager.default.contentsOfDirectory(atPath: folder(id).appending(path: Self.texts).path)) ?? []
        return Held(lines: ResearchLog.lines(data), texts: Set(texts.filter { $0.hasSuffix(".txt") }.map { String($0.dropLast(4)) }))
    }

    func textData(_ id: String, _ digest: String) -> Data? { frozen(id, digest).map { Data($0.utf8) } }

    /// A version that lost to later ones of the other side, kept until the person chooses.
    private struct Kept: Codable {
        let lost: InvestmentRecord
        let lostOnMac: Bool
    }

    private static let overtakenFile = "两处改过.json"
    private static let choosable: Set<String> = ["thesis", "evidence", "link", "task", "metric", "observation"]

    private func kept(_ id: String) throws -> [String: Kept] {
        let file = folder(id).appending(path: Self.overtakenFile)
        guard FileManager.default.fileExists(atPath: file.path) else { return [:] }
        // A broken note must not stop the project from opening or syncing. The log still has every version.
        return (try? JSONDecoder().decode([String: Kept].self, from: Data(contentsOf: file))) ?? [:]
    }

    private func keep(_ all: [String: Kept], _ id: String) throws {
        try JSONEncoder().encode(all).write(to: folder(id).appending(path: Self.overtakenFile), options: Self.writing)
    }

    /// The person has chosen.
    func settled(_ id: String, record key: String) throws {
        var all = try kept(id)
        guard all.removeValue(forKey: key) != nil else { return }
        try keep(all, id)
    }

    /// Records that each side changed since they last met, one of them more often than the other. The log keeps both
    /// versions, but the project shows only the later one, so the other is noted for the person.
    private func note(_ id: String, phone: [InvestmentCommit], mac: [InvestmentCommit]) throws {
        func last(_ commits: [InvestmentCommit]) -> [String: InvestmentRecord] {
            commits.flatMap(\.items).compactMap(\.record).filter { Self.choosable.contains($0.type) }
                .reduce(into: [:]) { if $1.rev >= $0[$1.key]?.rev ?? 0 { $0[$1.key] = $1 } }
        }
        let mine = last(phone), theirs = last(mac)
        var all = try kept(id), changed = false
        for (key, one) in mine {
            // With the same version number the project itself shows both.
            guard let other = theirs[key], one.rev != other.rev, one.data != other.data else { continue }
            all[key] = Kept(lost: one.rev < other.rev ? one : other, lostOnMac: one.rev > other.rev)
            changed = true
        }
        if changed { try keep(all, id) }
    }

    /// Lines that the Mac has. It is the one that rewrites a line, so its words of a commit count.
    /// `onMac` names all the commits that the Mac has.
    func receive(_ id: String, lines: [Data], onMac: Set<String>) throws {
        guard isName(id) else { return }
        let file = folder(id).appending(path: Self.log)
        let old = FileManager.default.fileExists(atPath: file.path) ? try Data(contentsOf: file) : Data()
        guard let new = ResearchLog.merge(old, lines, replacing: true), new.count <= Self.logBytes,
              InvestmentProject(id: id, commits: ResearchLog.lines(new).compactMap { try? JSONDecoder().decode(InvestmentCommit.self, from: $0.line) }) != nil else { return }
        try FileManager.default.createDirectory(at: folder(id), withIntermediateDirectories: true)
        let had = ResearchLog.lines(old), known = Set(had.map(\.id))
        func commits(_ lines: [Data]) -> [InvestmentCommit] { lines.compactMap { try? JSONDecoder().decode(InvestmentCommit.self, from: $0) } }
        // Noted before the lines are written, which make the two sides look alike.
        try note(id, phone: commits(had.filter { !onMac.contains($0.id) }.map(\.line)),
                 mac: commits(lines.filter { ResearchLog.id(of: $0).map { !known.contains($0) } == true }))
        try new.write(to: file, options: Self.writing)
        discardUnused(id)
    }

    /// A text that the Mac has. It is kept only when a material of the project still quotes it.
    func receive(_ id: String, text: Data) throws {
        guard let words = String(data: text, encoding: .utf8), let project = try? load(id) else { return }
        let digest = InvestmentText.digest(words)
        guard project.materials.values.contains(where: { $0.available && $0.digest == digest }) else { return }
        let texts = folder(id).appending(path: Self.texts, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: texts, withIntermediateDirectories: true)
        try text.write(to: texts.appending(path: digest + ".txt"), options: Self.writing)
    }

    /// A withdrawn text goes as soon as no other material of the project has the same words.
    private func discardUnused(_ id: String) {
        guard let project = try? load(id) else { return }
        let used = Set(project.materials.values.filter(\.available).map(\.digest))
        for digest in project.materials.values.map(\.digest) where !used.contains(digest) {
            try? FileManager.default.removeItem(at: folder(id).appending(path: Self.texts).appending(path: digest + ".txt"))
        }
    }

    private var ledger: URL { root.appending(path: "synced.json") }

    /// The projects that the library with this name has had. One of them that is gone there was taken away on the Mac.
    func synced(with library: String) -> Set<String> {
        let all = (try? JSONDecoder().decode([String: Set<String>].self, from: Data(contentsOf: ledger))) ?? [:]
        return all[library] ?? []
    }

    func remember(_ id: String, in library: String) throws {
        var all: [String: Set<String>] = [:]
        if FileManager.default.fileExists(atPath: ledger.path) { all = try JSONDecoder().decode([String: Set<String>].self, from: Data(contentsOf: ledger)) }
        guard all[library, default: []].insert(id).inserted else { return }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONEncoder().encode(all).write(to: ledger, options: Self.writing)
    }

    private struct Refused: Error {
        let status: Int
        let reason: String
    }

    public static func isOperation(_ name: String) -> Bool { name.hasPrefix("investment_") }

    /// Takes the request's body and returns the answer's, both as JSON.
    func answer(_ operation: String, _ body: Data?) -> (status: Int, data: Data) {
        let input = (body.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
        let (status, value) = outcome(operation, input)
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: .withoutEscapingSlashes) else { return (500, Data(#"{"error":"storage_failed"}"#.utf8)) }
        return (status, data)
    }

    private func outcome(_ operation: String, _ input: [String: Any]) -> (Int, Any) {
        do {
            return (200, try value(operation, input))
        } catch let refused as Refused {
            return (refused.status, ["error": refused.reason])
        } catch let problem as InvestmentProblem {
            return (problem.code, ["error": problem.reason])
        } catch {
            return (500, ["error": "storage_failed"])
        }
    }

    private func value(_ operation: String, _ input: [String: Any]) throws -> Any {
        switch operation {
        case "investment_list":
            return ["items": try all().filter { !$0.info.archived }.map(summary), "next": NSNull()] as [String: Any]
        case "investment_today":
            return ["items": try all().filter { !$0.info.archived }.compactMap(agenda), "next": NSNull()] as [String: Any]
        case "investment_get":
            return try page(load(text(input, "id")))
        case "investment_material_read":
            let project = try load(text(input, "id"))
            let id = text(input, "material")
            guard let material = project.materials[id] else { throw Refused(status: 404, reason: "not_found") }
            guard project.isReadable(id), let frozen = frozen(project.id, material.digest) else { throw Refused(status: 404, reason: "material_withdrawn") }
            let parts = InvestmentText(frozen)
            return ["id": id, "title": material.title, "body": parts.body, "summary": parts.summary]
        case "investment_create":
            return try create(input)
        case "investment_write":
            return try write(input)
        default:
            throw Refused(status: 403, reason: "primary_only")
        }
    }

    private func text(_ input: [String: Any], _ name: String) -> String { input[name] as? String ?? "" }

    // MARK: Answers

    private func summary(_ project: InvestmentProject) throws -> [String: Any] {
        ["id": project.id, "kind": project.info.kind, "state": project.info.state, "lead": project.info.lead,
         "rev": project.seq, "seq": project.info.seq, "updated": project.latest, "access": "lead", "readonly": false,
         "data": try json(project.info.data)]
    }

    private func agenda(_ project: InvestmentProject) -> [String: Any]? {
        let due = project.due(on: InvestmentClock.day(now(), in: project.info.zone), viewer: Self.member)
        guard !due.isEmpty else { return nil }
        return ["id": project.id, "name": project.info.name, "due": due.map { one in
            ["key": one.id, "date": one.date, "type": one.record.type, "id": one.record.id,
             "label": ["statement", "question", "title"].lazy.map { one.record.text($0) }.first { !$0.isEmpty } ?? ""]
        }]
    }

    /// Always the whole project from the start, so that a record that is gone leaves the pages as well.
    private func page(_ project: InvestmentProject) throws -> [String: Any] {
        let materials = project.materials.values.map { material -> [String: Any] in
            var entry: [String: Any] = ["id": material.id, "digest": material.digest, "title": material.title, "readable": project.isReadable(material.id)]
            if let excerpts = material.excerpts { entry["excerpts"] = excerpts }
            return entry
        }
        return ["project": try summary(project), "records": try project.currentRecords.map { try json($0) },
                "next": NSNull(), "view": "", "reset": true,
                "members": [["member": Self.member, "name": "我", "active": true] as [String: Any]], "materials": materials,
                "today": InvestmentClock.day(now(), in: project.info.zone), "due": [Any](), "locked": [Any](),
                "conflicts": try project.conflicts.map { try $0.versions.map { try json($0) } },
                "overtaken": try overtaken(project).map { try json($0) }]
    }

    private func overtaken(_ project: InvestmentProject) throws -> [ResearchOvertaken] {
        let clashing = Set(project.conflicts.compactMap(\.versions.first?.key))
        return try kept(project.id).sorted { $0.key < $1.key }.compactMap { key, one in
            guard !clashing.contains(key), let current = project.versions(one.lost.type, one.lost.id).last,
                  current.data != one.lost.data else { return nil }
            return ResearchOvertaken(lost: one.lost, current: current, lostOnMac: one.lostOnMac)
        }
    }

    private func json(_ value: some Encodable) throws -> Any {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(value), options: .fragmentsAllowed)
    }

    private func decoded<T: Decodable>(_ type: T.Type, _ value: Any?) throws -> T {
        guard let value, JSONSerialization.isValidJSONObject(value) else { throw Refused(status: 400, reason: "invalid_request") }
        return try JSONDecoder().decode(type, from: JSONSerialization.data(withJSONObject: value))
    }

    // MARK: Changes

    private func create(_ input: [String: Any]) throws -> Any {
        let request = text(input, "request").lowercased(), kind = text(input, "kind")
        guard !request.isEmpty, ResearchWords.kinds.contains(where: { $0.id == kind }) else { throw Refused(status: 400, reason: "invalid_request") }
        // The same request again makes no second project.
        let id = Self.prefix + InvestmentText.digest(request).prefix(12)
        if FileManager.default.fileExists(atPath: folder(id).appending(path: Self.log).path) { return ["id": id] }
        let data: InvestmentValue = try decoded(InvestmentValue.self, input["data"])
        try InvestmentSchema.validProject(data)
        let time = now()
        let info = InvestmentInfo(kind: kind, lead: Self.member, seq: 1, data: data)
        var items: [InvestmentCommit.Item] = [.init(project: info)]
        if kind == "enterprise" {
            let baseline = InvestmentChange("option", "baseline", ["name": "维持现状或暂缓", "baseline": true])
            items += try InvestmentProject(id: id, info: info).stage([baseline], author: Self.member, members: [Self.member], now: time) { _ in nil }.map { .init(record: $0) }
        }
        try FileManager.default.createDirectory(at: folder(id), withIntermediateDirectories: true)
        try append(InvestmentCommit(id: request, at: time, items: items), to: id)
        return ["id": id]
    }

    private func write(_ input: [String: Any]) throws -> Any {
        let id = text(input, "id"), request = text(input, "request").lowercased()
        let (current, commits) = try read(id)
        // The same request is stored once, however often it is sent.
        if commits.contains(request) { return ["id": id, "rev": current.seq] }
        guard !request.isEmpty else { throw Refused(status: 400, reason: "invalid_request") }
        guard !current.info.archived else { throw Refused(status: 409, reason: "archived") }
        var project = current
        var items: [InvestmentCommit.Item] = []
        let time = max(now(), current.latest)
        var changes = (input["changes"] as? [[String: Any]]) ?? []
        if let material = input["material"] as? [String: Any] {
            let new = try add(material, to: project, at: time)
            if let added = new.added {
                items.append(.init(material: added))
                project.apply(InvestmentCommit(at: time, items: [.init(material: added)]))
            } else {
                // The same text of the same source is there already. The new records quote that one.
                let asked = material["id"] as? String ?? ""
                changes = changes.map { change in
                    var change = change
                    if var data = change["data"] as? [String: Any], data["material"] as? String == asked {
                        data["material"] = new.id
                        change["data"] = data
                    }
                    return change
                }
            }
        }
        let wanted = try changes.map { change -> InvestmentChange in
            guard let type = change["type"] as? String, let record = change["id"] as? String, let base = change["base"] as? Int else { throw Refused(status: 400, reason: "invalid_request") }
            // No data deletes, which only comes up when the person keeps the side that had deleted.
            return InvestmentChange(type, record, base: base, change["data"] is NSNull ? nil : try decoded(InvestmentValue.self, change["data"]))
        }
        if !wanted.isEmpty {
            let records = try project.stage(wanted, author: Self.member, members: [Self.member], now: time) { frozen(id, $0.digest) }
            items += records.map { .init(record: $0) }
        }
        guard !items.isEmpty else { return ["id": id, "rev": current.seq] }
        let commit = InvestmentCommit(id: request, at: time, items: items)
        try append(commit, to: id)
        project = current
        project.apply(commit)
        return ["id": id, "rev": project.seq]
    }

    /// Freezes the text of an article. `added` is nil when the project has it already.
    private func add(_ input: [String: Any], to project: InvestmentProject, at time: Int) throws -> (id: String, added: InvestmentMaterial?) {
        guard let id = input["id"] as? String, InvestmentSchema.isID(id), let body = input["text"] as? String else { throw Refused(status: 400, reason: "invalid_request") }
        let text = InvestmentText(body: body, summary: input["summary"] as? String ?? "")
        guard SparkText.hasVisibleText(text.body) else { throw Refused(status: 400, reason: "invalid_request") }
        guard text.frozen.utf8.count <= InvestmentLimits.textBytes else { throw Refused(status: 413, reason: "project_limit") }
        let resource = input["resource"] as? String ?? "text:" + text.digest.prefix(32)
        if let same = project.materials.values.first(where: { $0.available && $0.digest == text.digest && $0.resource == resource }) { return (same.id, nil) }
        guard project.materials[id] == nil else { throw Refused(status: 409, reason: "revision_conflict") }
        let texts = folder(project.id).appending(path: Self.texts, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: texts, withIntermediateDirectories: true)
        // The limit of the Mac, so that a project that was filled here can go there.
        let held = try FileManager.default.contentsOfDirectory(at: texts, includingPropertiesForKeys: [.fileSizeKey])
            .reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        guard held + text.frozen.utf8.count <= InvestmentLimits.totalTextBytes else { throw Refused(status: 413, reason: "project_limit") }
        try Data(text.frozen.utf8).write(to: texts.appending(path: text.digest + ".txt"), options: Self.writing)
        let title = input["title"] as? String ?? ""
        return (id, InvestmentMaterial(id: id, owner: Self.member, kind: "document", resource: resource, sourceRev: input["rev"] as? Int ?? 0,
                                       digest: text.digest, title: String(title.prefix(300)), added: time, model: .external, seq: project.seq + 1))
    }

    // MARK: Files

    private static var writing: Data.WritingOptions {
        #if os(iOS)
        [.atomic, .completeFileProtection]
        #else
        [.atomic]
        #endif
    }

    private func folder(_ id: String) -> URL { root.appending(path: id, directoryHint: .isDirectory) }

    private func frozen(_ project: String, _ digest: String) -> String? {
        guard let data = try? Data(contentsOf: folder(project).appending(path: Self.texts).appending(path: digest + ".txt")),
              let text = String(data: data, encoding: .utf8), InvestmentText.digest(text) == digest else { return nil }
        return text
    }

    /// Those that cannot be read are left out, and stay as they are on the disk.
    private func all() throws -> [InvestmentProject] {
        let names = try names()
        var found = [InvestmentProject](), problem: Error?
        for name in names {
            do { found.append(try load(name)) } catch { problem = error }
        }
        // A locked phone reads nothing at all, which must not look like having no project.
        if found.isEmpty, let problem { throw problem }
        return found
    }

    private func isName(_ id: String) -> Bool { id.hasPrefix(Self.prefix) && !id.contains("/") && id.utf8.count <= 200 }

    private func names() throws -> [String] {
        guard FileManager.default.fileExists(atPath: root.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(atPath: root.path).filter {
            // A folder without a log is what stays of a start that failed. It is no project.
            isName($0) && FileManager.default.fileExists(atPath: folder($0).appending(path: Self.log).path)
        }.sorted()
    }

    private func load(_ id: String) throws -> InvestmentProject { try read(id).project }

    private struct Version: Decodable { let version: Int }

    private func read(_ id: String) throws -> (project: InvestmentProject, commits: Set<String>) {
        guard id.hasPrefix(Self.prefix), !id.contains("/") else { throw Refused(status: 404, reason: "not_found") }
        let data: Data
        do { data = try Data(contentsOf: folder(id).appending(path: Self.log)) } catch CocoaError.fileReadNoSuchFile { throw Refused(status: 404, reason: "not_found") }
        let decoder = JSONDecoder()
        var commits = [InvestmentCommit]()
        for line in data.split(separator: 0x0A) {
            let commit = try? decoder.decode(InvestmentCommit.self, from: line)
            // A newer version may have changed what a line holds. Nothing may be written over it.
            guard (commit?.version ?? (try? decoder.decode(Version.self, from: line).version) ?? 1) == 1 else { throw Refused(status: 409, reason: "newer_version") }
            if let commit { commits.append(commit) }
        }
        let ordered = commits.enumerated().sorted { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }.map(\.element)
        guard let project = InvestmentProject(id: id, commits: ordered) else { throw Refused(status: 500, reason: "storage_failed") }
        return (project, Set(commits.map(\.id)))
    }

    /// The whole log is written anew beside the old one, so a line is there completely or not at all.
    private func append(_ commit: InvestmentCommit, to id: String) throws {
        let file = folder(id).appending(path: Self.log)
        var data = FileManager.default.fileExists(atPath: file.path) ? try Data(contentsOf: file) : Data()
        if let last = data.last, last != 0x0A { data.append(0x0A) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        data.append(try encoder.encode(commit))
        data.append(0x0A)
        guard data.count <= Self.logBytes else { throw Refused(status: 413, reason: "project_limit") }
        try data.write(to: file, options: Self.writing)
    }
}
