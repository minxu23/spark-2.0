import Foundation
import SparkCore

/// A project of this phone is put on a service, when the person asks for it and only then.
///
/// The service takes it as writes of a paired phone, one after the other. What was deleted or withdrawn stays behind.
/// The writes are laid down before the first is sent, so that a broken connection is followed by the same ones.
extension PhoneResearch {
    struct Change: Codable, Sendable {
        let type, id: String
        let base: Int
        var data: InvestmentValue
    }

    struct Write: Codable, Sendable {
        let request: String
        var changes: [Change]
        var material: InvestmentValue?
    }

    /// One project on one service.
    struct Upload: Codable, Sendable {
        var request = UUID().uuidString.lowercased()
        let kind, name, zone: String
        var writes: [Write]
        var sent = 0
        /// The id on the service, once it has started the project.
        var project: String?
        /// When everything was there.
        var finished: Int?
    }

    private static let uploadable: Set<String> = ["thesis", "evidence", "link", "task", "metric", "observation", "decision"]
    private static let uploadFile = "上传.json"

    private func uploads(_ id: String) throws -> [String: Upload] {
        let file = folder(id).appending(path: Self.uploadFile)
        guard FileManager.default.fileExists(atPath: file.path) else { return [:] }
        return try JSONDecoder().decode([String: Upload].self, from: Data(contentsOf: file))
    }

    func keep(_ upload: Upload, of id: String, on service: String) throws {
        var all = try uploads(id)
        all[service] = upload
        try JSONEncoder().encode(all).write(to: folder(id).appending(path: Self.uploadFile), options: Self.writing)
    }

    /// When the project was put on this service. Nil when it was not, or not completely.
    public func uploaded(_ id: String, to service: String) -> Int? { (try? uploads(id))?[service]?.finished }

    /// What is left to send, laid down now if this is the first try.
    func upload(_ id: String, to service: String) throws -> Upload {
        if let known = try uploads(id)[service] { return known }
        var upload = try plan(id)
        upload.sent = 0
        try keep(upload, of: id, on: service)
        return upload
    }

    /// Whether both ends of a link go up.
    private static func holds(_ link: InvestmentValue, _ live: Set<String>) -> Bool {
        live.contains("evidence:" + link.text("evidence")) && live.contains((link["target"]?.text("type") ?? "") + ":" + (link["target"]?.text("id") ?? ""))
    }

    /// A version as a client may send it. The service stamps a diary itself, and refuses a name of what it doesn't get,
    /// such as a condition or a subject that the Mac added.
    private static func carried(_ data: InvestmentValue, _ live: Set<String>) -> InvestmentValue {
        var value = InvestmentSchema.sent(data).setting("conditions", nil).setting("signal", nil).setting("memo", nil).setting("subject", nil)
        if let tasks = value["tasks"]?.array {
            value = value.setting("tasks", .list(tasks.filter { live.contains("task:" + ($0.string ?? "")) }))
        }
        // The subject of evidence is its own words.
        if let subject = data["subject"], data["material"] != nil { value = value.setting("subject", subject) }
        return value
    }

    private func plan(_ id: String) throws -> Upload {
        let data = try Data(contentsOf: folder(id).appending(path: Self.log))
        let commits = ResearchLog.lines(data).compactMap { try? JSONDecoder().decode(InvestmentCommit.self, from: $0.line) }
            .enumerated().sorted { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }.map(\.element)
        guard let project = InvestmentProject(id: id, commits: commits) else { throw CocoaError(.fileReadCorruptFile) }
        let request = UUID().uuidString.lowercased()

        // Only what stands now goes up, with the versions that led there.
        var live = Set(project.currentRecords.filter { record in
            Self.uploadable.contains(record.type) && (record.type != "decision" || record.text("kind") == "diary")
        }.map(\.key))
        var texts = [String: InvestmentText]()
        for record in project.currentRecords where record.type == "evidence" {
            if let material = project.materials[record.text("material")], material.available, let words = textData(id, material.digest) {
                texts[material.id] = InvestmentText(String(decoding: words, as: UTF8.self))
            } else {
                live.remove(record.key)
            }
        }
        for record in project.currentRecords where record.type == "link" && !(record.data.map { Self.holds($0, live) } ?? false) {
            live.remove(record.key)
        }
        // The service keeps one material for one text, so the others point to it.
        var first = [String: String](), same = [String: String]()
        for material in texts.keys.sorted() {
            let digest = project.materials[material]!.digest
            same[material] = first[digest] ?? material
            first[digest] = same[material]
        }

        var writes = [Write](), versions = [String: (rev: Int, count: Int)](), brought = Set<String>()
        for commit in commits {
            var changes = [Change](), material: InvestmentValue?, part = 0
            func close() {
                guard !changes.isEmpty else { return }
                writes.append(Write(request: "\(request)-\(commit.id)-\(part)", changes: changes, material: material))
                (changes, material, part) = ([], nil, part + 1)
            }
            for record in commit.items.compactMap(\.record) where live.contains(record.key) {
                // A second version with the same number lost to the first, and a deletion is followed by what stands now.
                guard let data = record.data, record.rev > versions[record.key]?.rev ?? 0 else { continue }
                if record.type == "link" && !Self.holds(data, live) { continue }
                var value = Self.carried(data, live)
                var new: InvestmentValue?
                if record.type == "evidence" {
                    guard let used = same[record.text("material")], let source = project.materials[used], let words = texts[used] else { continue }
                    value = value.setting("material", .text(used))
                    if brought.insert(used).inserted {
                        var entry: InvestmentValue = ["id": .text(used), "kind": .text(["manual", "pdf", "transcript"].contains(source.kind) ? source.kind : "document"),
                                                      // The service takes no text without a name.
                                                      "title": .text(SparkText.hasVisibleText(source.title) ? source.title : "未命名"), "text": .text(words.body), "summary": .text(words.summary)]
                        if !source.origin.isEmpty { entry = entry.setting("origin", .text(source.origin)) }
                        if !source.published.isEmpty { entry = entry.setting("published", .text(source.published)) }
                        new = entry
                    }
                }
                // A write takes one new material and twenty changes.
                if new != nil && material != nil || changes.count == InvestmentLimits.changes { close() }
                material = new ?? material
                let count = versions[record.key]?.count ?? 0
                changes.append(Change(type: record.type, id: record.id, base: count, data: value))
                versions[record.key] = (record.rev, count + 1)
            }
            close()
        }
        return Upload(request: request, kind: project.info.kind, name: project.info.data["name"]?.string ?? "",
                      zone: project.info.data["timezone"]?.string ?? "UTC", writes: writes)
    }
}

extension Research {
    /// The service that projects of this phone can be put on. Nil when there is none, or it is too old for that.
    public var uploadPlace: String? {
        guard let connection = service, connection.info.investment?.upload == true else { return nil }
        return connection.identity.service
    }

    public func uploaded(_ id: String) async -> Int? {
        guard let place = uploadPlace else { return nil }
        return await session?.library?.studies.uploaded(id, to: place)
    }

    /// Puts a project of this phone on the service. It stays on the phone as well, and the two go their own ways.
    public func upload(_ id: String) async -> String? {
        guard Self.isOnPhone(id), let store = session?.library?.studies, let connection = service,
              connection.info.investment?.upload == true else { return Self.gone }
        let place = connection.identity.service, member = InvestmentValue.text(connection.info.member)
        do {
            var upload = try await store.upload(id, to: place)
            guard upload.finished == nil else { return nil }
            if upload.project == nil {
                upload.project = try await connection.writer.createResearch(request: upload.request, kind: upload.kind, name: upload.name, zone: upload.zone)
                try await store.keep(upload, of: id, on: place)
            }
            let project = upload.project!
            for write in upload.writes.dropFirst(upload.sent) {
                let changes = write.changes.map { change in
                    // The person of the phone is known to the service under another name.
                    let data = change.data["owner"]?.string == PhoneResearch.member ? change.data.setting("owner", member) : change.data
                    return ResearchChange(type: change.type, id: change.id, base: change.base, data: data)
                }
                try await connection.writer.writeResearch(project, request: write.request, changes: changes, material: write.material)
                upload.sent += 1
                try await store.keep(upload, of: id, on: place)
            }
            (upload.finished, upload.writes) = (Int(Date().timeIntervalSince1970), [])
            upload.sent = 0
            try await store.keep(upload, of: id, on: place)
        } catch {
            await connection.session?.check(error, from: connection)
            return Self.message(error)
        }
        await load()
        return nil
    }
}

extension ResearchFile {
    /// "Team" or "Cloud", when this project of the phone can be put there.
    public var uploadName: String? {
        guard Research.isOnPhone(id), let place = research?.uploadPlace else { return nil }
        return place == ServiceMode.team.rawValue ? "Team" : "Cloud"
    }

    public func uploaded() async -> Int? { await research?.uploaded(id) }

    public func upload() async -> String? {
        guard let research else { return Research.gone }
        return await research.upload(id)
    }
}
