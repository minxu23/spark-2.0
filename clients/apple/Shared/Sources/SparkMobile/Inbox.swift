import Foundation
import Observation
import SparkCore

/// Something the person collected on this phone. It is sent nowhere until the person confirms it in Spark.
public struct InboxItem: Codable, Sendable, Equatable, Identifiable {
    public struct File: Codable, Sendable, Equatable {
        public let name: String
        public let size: Int
        public let digest: String
    }

    /// What was confirmed, exactly as it goes out. Asking again sends the same, so the service stores it once.
    public struct Submission: Codable, Sendable, Equatable {
        public enum State: String, Codable, Sendable {
            /// The request may have arrived.
            case asked
            case sent
        }
        public enum Content: Codable, Sendable, Equatable {
            case document(id: String, title: String, body: String, category: String?, source: String?)
            case episode(video: String, allowAudio: Bool)
        }

        let identity: ReadingStore.Identity
        /// The service itself. Nil in the files of earlier versions.
        var place: String?
        let request: String
        public let content: Content
        /// The model that the person was shown, so that no other one is ever paid for.
        var model: String? = nil
        public internal(set) var state: State
        public internal(set) var at: Date
        /// The task that an episode became.
        public internal(set) var task: String?
    }

    public let id: UUID
    public let created: Date
    public var title: String
    public var address: String?
    /// The words that were shared, or a note written in Spark.
    public var text: String
    public var remark: String
    public let files: [File]
    /// The person wants it only here.
    public var staysHere: Bool
    public internal(set) var submission: Submission?
    /// It was stored while no service was there, and the share sheet said that it goes into the library of this phone.
    var goesToLibrary: Bool?
    /// The person wants to find it under 「稍后再读」. Nil in the files of earlier versions.
    public var later: Bool?
    /// It came through the share sheet, which shows it as 「剪藏」. Nil for what was written in Spark.
    public var shared: Bool?
    /// Older items have no origin marker. Images already placed in a paragraph are not appended again.
    var visibleKind: VisiblePage.Kind?
    var placedPictures: [String]?
    /// Only set by the explicit episode intake. A shared video may still be a clip.
    var episodeSource: String?
    var learningPlaylist: Bool?
    public mutating func markEpisode(source: String, learning: Bool) {
        guard submission == nil, address != nil, text.isEmpty, files.isEmpty, visibleKind == nil else { return }
        episodeSource = source
        learningPlaylist = learning ? true : nil
    }

    public enum Place: Sendable { case waiting, here, sent }

    /// The one list that shows this item. What was asked waits for its answer, wherever it was kept before.
    public var place: Place { submission.map { $0.state == .sent ? .sent : .waiting } ?? (staysHere ? .here : .waiting) }

    public init(title: String, address: String? = nil, text: String = "", remark: String = "", files: [File] = [], staysHere: Bool = false) {
        (id, created) = (UUID(), Date())
        (self.title, self.address, self.text, self.remark, self.files, self.staysHere) = (title, address, text, remark, files, staysHere)
    }

    /// The episode that the address names, or nil for every other page.
    public var video: String? { address.flatMap(Self.video(in:)) }

    public static func video(in address: String) -> String? {
        guard let parts = URLComponents(string: address), ["http", "https"].contains(parts.scheme?.lowercased()),
              let host = parts.host?.lowercased() else { return nil }
        let steps = parts.path.split(separator: "/").map(String.init)
        let id: String? = switch host {
        case "youtu.be": steps.first
        case "youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com":
            steps.first == "watch" ? parts.queryItems?.first { $0.name == "v" }?.value
                : ["shorts", "live", "embed"].contains(steps.first ?? "") && steps.count > 1 ? steps[1] : nil
        default: nil
        }
        return id.flatMap { $0.wholeMatch(of: /[A-Za-z0-9_-]{11}/) == nil ? nil : $0 }
    }

    public var kindTitle: String {
        switch submission?.content {
        case .episode: return "节目"
        // The same address may have been sent as a plain link.
        case .document where address != nil: return "网页"
        default: if video != nil { return "YouTube 链接" }
        }
        if address != nil { return "网页" }
        return files.isEmpty ? "文字" : files.count == 1 ? "文件" : "\(files.count)个文件"
    }

    /// The item as text for another app.
    public var exported: String { "# \(title)\n\n\(body)\n" }

    /// The text of the document. A page that was not read says so, so its link is never taken for the whole article.
    var body: String {
        var parts = [String]()
        if visibleKind != nil, let address { parts.append("原网页：" + address) }
        if !remark.isEmpty { parts.append(remark) }
        if visibleKind == .partial { parts.append("仅保存了分享时可见的部分。") }
        if !text.isEmpty {
            let article = visibleKind == .article || visibleKind == .partial
            parts.append(address == nil || article ? text : text.split(separator: "\n", omittingEmptySubsequences: false).map { "> " + $0 }.joined(separator: "\n"))
        }
        if let address {
            if visibleKind == nil { parts.append("原网页：" + address) }
            if text.isEmpty { parts.append(LocalLibrary.placeholder) }
        }
        parts += files.filter { placedPictures?.contains($0.name) != true }.map { "![[\($0.name)]]" }
        return parts.joined(separator: "\n\n")
    }
}

/// The collected items, one folder each. The share extension and the app use the same folder, so every step is a single move or replacement.
public struct InboxFolder: Sendable {
    public enum Problem: Error, Equatable { case tooLarge, tooMany, empty, disk }

    /// The limits of the service for one document.
    public static let maxBytes = 10 * 1024 * 1024
    public static let maxFiles = 32

    let root: URL

    public init(_ root: URL) { self.root = root }

    /// The folder of the items, to be watched.
    public var path: String { root.path }

    public func prepare() { try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }

    /// The folder that both parts of Spark may open.
    public static func shared(group: String) -> InboxFolder? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group).map { InboxFolder($0.appending(path: "Inbox")) }
    }

    /// Whether Spark puts what is shared straight into the library of this phone, because there is no service to choose.
    /// Spark notes it for the share sheet, which knows of no connection.
    public var goesToLibrary: Bool {
        get { FileManager.default.fileExists(atPath: mark.path) }
        nonmutating set {
            guard newValue != goesToLibrary else { return }
            if newValue { FileManager.default.createFile(atPath: mark.path, contents: nil) } else { try? FileManager.default.removeItem(at: mark) }
        }
    }

    /// The colours that the person chose in Spark. It notes them for the share sheet, which cannot read its settings.
    public var look: (palette: Palette, shade: Appearance.Shade) {
        get {
            let words = (try? String(contentsOf: colours, encoding: .utf8))?.split(separator: " ").map(String.init) ?? []
            return (words.first.flatMap(Palette.init) ?? .cloud, words.last.flatMap(Appearance.Shade.init) ?? .system)
        }
        nonmutating set {
            guard newValue != look else { return }
            try? "\(newValue.palette.rawValue) \(newValue.shade.rawValue)".write(to: colours, atomically: true, encoding: .utf8)
        }
    }

    private var colours: URL { root.deletingLastPathComponent().appending(path: "look") }
    private var mark: URL { root.deletingLastPathComponent().appending(path: "library-only") }

    private static var options: Data.WritingOptions {
        #if os(iOS)
        [.atomic, .completeFileProtection]
        #else
        .atomic
        #endif
    }

    /// Nil while the phone is locked.
    var draft: String? {
        get {
            do { return try String(contentsOf: root.appending(path: ".draft.txt"), encoding: .utf8) } catch CocoaError.fileReadNoSuchFile { return "" } catch { return nil }
        }
        nonmutating set {
            let file = root.appending(path: ".draft.txt")
            guard let newValue, !newValue.isEmpty else { try? FileManager.default.removeItem(at: file); return }
            try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try? Data(newValue.utf8).write(to: file, options: Self.options)
        }
    }

    private func folder(_ id: UUID) -> URL { root.appending(path: id.uuidString) }

    /// Safe names that differ, because the service refuses paths and repeated names.
    static func names(_ wanted: [String]) -> [String] {
        var used = Set<String>()
        return wanted.map { name in
            let allowed = String(String.UnicodeScalarView(name.precomposedStringWithCanonicalMapping.unicodeScalars.filter {
                !"/\\:[]|%".unicodeScalars.contains($0) && ![.control, .format, .surrogate].contains($0.properties.generalCategory)
            }))
            let clean = String(allowed.drop { $0 == "." || $0 == " " })
            let dot = clean.lastIndex(of: ".") ?? clean.endIndex
            let stem = String(clean[..<dot].prefix(120)), end = String(clean[dot...].prefix(20))
            var result = (stem.isEmpty ? "文件" : stem) + end, number = 2
            while !used.insert(result.lowercased()).inserted {
                result = (stem.isEmpty ? "文件" : stem) + " \(number)" + end
                number += 1
            }
            return result
        }
    }

    /// Writes everything beside the inbox and moves it in at the end, so an item is there completely or not at all.
    public func add(title: String, address: String? = nil, text: String = "", remark: String = "",
                    files: [(name: String, data: Data)] = [], staysHere: Bool = false, later: Bool = false, shared: Bool = false,
                    visiblePage: VisiblePage? = nil, episodeSource: String? = nil) throws -> InboxItem {
        var files = files, text = text, address = address, title = title
        var placed = [String]()
        if let page = visiblePage {
            address = page.address
            text = ""
            if title.isEmpty || title.hasPrefix("https://") { title = page.title.isEmpty ? page.address : page.title }
            if page.kind != .link {
                let existing = zip(Self.names(files.map(\.name)), files).map {
                    LocalLibrary.Entry.File(name: $0, digest: "", size: $1.data.count)
                }
                let taken = PagePictures.embedded(page.text, data: page.embedded, beside: existing, page: page.address)
                placed = taken.files.map(\.name)
                files += taken.files
                text = [page.kind == .selection ? "" : page.facts.line, taken.text].filter { !$0.isEmpty }.joined(separator: "\n\n")
            }
        }
        guard files.count <= Self.maxFiles else { throw Problem.tooMany }
        guard files.reduce(0, { $0 + $1.data.count }) <= Self.maxBytes else { throw Problem.tooLarge }
        guard address != nil || SparkText.hasVisibleText(text) || !files.isEmpty else { throw Problem.empty }
        let names = Self.names(files.map(\.name))
        var item = InboxItem(title: title, address: address, text: text, remark: remark, files: zip(names, files).map {
            .init(name: $0, size: $1.data.count, digest: SparkTransport.fingerprint($1.data))
        }, staysHere: staysHere)
        (item.goesToLibrary, item.later, item.shared) = (goesToLibrary, later ? true : nil, shared ? true : nil)
        item.visibleKind = visiblePage?.kind
        if visiblePage == nil, address != nil, files.isEmpty, text.isEmpty {
            item.episodeSource = episodeSource
        }
        if !placed.isEmpty { item.placedPictures = placed }
        let making = root.appending(path: "." + item.id.uuidString)
        do {
            try FileManager.default.createDirectory(at: making, withIntermediateDirectories: true)
            for (file, content) in zip(item.files, files) { try content.data.write(to: making.appending(path: file.name), options: Self.options) }
            try JSONEncoder().encode(item).write(to: making.appending(path: ".item.json"), options: Self.options)
            try FileManager.default.moveItem(at: making, to: folder(item.id))
        } catch {
            try? FileManager.default.removeItem(at: making)
            throw Problem.disk
        }
        return item
    }

    /// The items, the latest first, and how many could not be read.
    public func load() -> (items: [InboxItem], damaged: Int) {
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        var items = [InboxItem](), damaged = 0
        // Left behind when the extension was ended in the middle.
        for rest in (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.creationDateKey])) ?? [] {
            guard rest.lastPathComponent.hasPrefix("."), UUID(uuidString: String(rest.lastPathComponent.dropFirst())) != nil,
                  let made = try? rest.resourceValues(forKeys: [.creationDateKey]).creationDate, made.timeIntervalSinceNow < -86_400 else { continue }
            try? FileManager.default.removeItem(at: rest)
        }
        for folder in folders {
            guard UUID(uuidString: folder.lastPathComponent) != nil else { continue }
            if let data = try? Data(contentsOf: folder.appending(path: ".item.json")), let item = try? JSONDecoder().decode(InboxItem.self, from: data),
               item.id.uuidString == folder.lastPathComponent {
                items.append(item)
            } else {
                damaged += 1
            }
        }
        return (items.sorted { ($0.created, $0.id.uuidString) > ($1.created, $1.id.uuidString) }, damaged)
    }

    func save(_ item: InboxItem) throws {
        // An item that was removed meanwhile must not come back.
        guard FileManager.default.fileExists(atPath: folder(item.id).path) else { throw Problem.disk }
        do { try JSONEncoder().encode(item).write(to: folder(item.id).appending(path: ".item.json"), options: Self.options) } catch { throw Problem.disk }
    }

    public func remove(_ id: UUID) throws {
        do { try FileManager.default.removeItem(at: folder(id)) } catch CocoaError.fileNoSuchFile {} catch { throw Problem.disk }
    }

    /// The content of a file, if it is still what was collected.
    public func data(_ file: InboxItem.File, of id: UUID) -> Data? {
        guard let data = try? Data(contentsOf: folder(id).appending(path: file.name)), SparkTransport.fingerprint(data) == file.digest else { return nil }
        return data
    }

    public func url(_ file: InboxItem.File, of id: UUID) -> URL { folder(id).appending(path: file.name) }

    /// The files have arrived at the service. The entry stays as a receipt.
    func dropFiles(of item: InboxItem) {
        for file in item.files { try? FileManager.default.removeItem(at: url(file, of: item.id)) }
    }
}

/// The list 「待提交」. It belongs to the phone and not to a service, because an item is there before its place is chosen.
@MainActor @Observable public final class Inbox {
    public private(set) var items = [InboxItem]()
    public private(set) var damaged = 0
    public private(set) var problem: String?
    /// Items that are on their way right now.
    public private(set) var sending = Set<UUID>()
    /// Items that are being put into the library of this phone.
    @ObservationIgnored var collecting = Set<UUID>()

    @ObservationIgnored public let folder: InboxFolder?
    /// The note that is being written. It survives when Spark is ended, in a file that is closed while the phone is locked.
    public var draft = "" { didSet { if draft != oldValue, isDraftRead { folder?.draft = draft } } }
    @ObservationIgnored private var isDraftRead = false

    public init(folder: InboxFolder?, defaults: UserDefaults = .standard) {
        self.folder = folder
        reload()
        // Where earlier versions kept it, outside that protection.
        if let old = defaults.string(forKey: "inbox.draft"), isDraftRead {
            if draft.isEmpty { draft = old; folder?.draft = old }
            if draft != old || folder?.draft == old { defaults.removeObject(forKey: "inbox.draft") }
        }
    }

    public var waiting: Int { items.filter { $0.place == .waiting }.count }

    /// The extension may have added something.
    public func reload() {
        guard let folder else { return problem = "这个安装包不能与系统分享共用存储，收录暂时不可用。" }
        (items, damaged) = folder.load()
        if !isDraftRead, let words = folder.draft {
            if draft.isEmpty { draft = words }
            isDraftRead = true
        }
    }

    /// A message belongs to the step that caused it, not to the next item that is opened.
    public func forgetProblem() { if folder != nil { problem = nil } }

    @discardableResult public func add(title: String, address: String? = nil, text: String = "", remark: String = "",
                                       files: [(name: String, data: Data)] = []) -> Bool {
        store(title: title, address: address, text: text, remark: remark, files: files) != nil
    }

    /// The same, and names the new item.
    public func store(title: String, address: String? = nil, text: String = "", remark: String = "", files: [(name: String, data: Data)] = [], episodeSource: String? = nil) -> UUID? {
        guard let folder else { return nil }
        do {
            let item = try folder.add(title: title, address: address, text: text, remark: remark, files: files,
                                      staysHere: episodeSource != nil, episodeSource: episodeSource)
            problem = nil
            reload()
            return item.id
        } catch {
            problem = Self.message(error)
            return nil
        }
    }

    func report(_ problem: String) { self.problem = problem }

    /// Changes what is not on its way yet.
    @discardableResult public func edit(_ id: UUID, _ change: (inout InboxItem) -> Void) -> Bool {
        guard let item = items.first(where: { $0.id == id }), item.submission == nil, !sending.contains(id) else { return false }
        var new = item
        change(&new)
        return new == item || save(new)
    }

    @discardableResult private func save(_ item: InboxItem) -> Bool {
        guard let folder, let index = items.firstIndex(where: { $0.id == item.id }) else { return false }
        do { try folder.save(item) } catch {
            problem = Self.message(error)
            return false
        }
        problem = nil
        items[index] = item
        return true
    }

    public func remove(_ id: UUID) {
        guard let folder, !sending.contains(id) else { return }
        do { try folder.remove(id) } catch { return problem = Self.message(error) }
        items.removeAll { $0.id == id }
    }

    public static func message(_ error: Error) -> String {
        switch error as? InboxFolder.Problem {
        case .tooLarge: "文件合计超过10 MB，没有存下。"
        case .tooMany: "一次最多收录32个文件。"
        case .empty: "没有可以收录的内容。"
        default: "没有存进这台设备，请检查剩余空间后重试。"
        }
    }

    // MARK: Sending

    /// Whether this connection may finish what was asked before. Another person must never receive it.
    public func belongs(_ item: InboxItem, to connection: Connection) -> Bool {
        item.submission.map { $0.identity == connection.identity && ($0.place ?? connection.route.place) == connection.route.place } ?? true
    }

    /// Sends one item that the person has just confirmed, or asks again about one without an answer.
    public func submit(_ id: UUID, to connection: Connection, asEpisode: Bool = false, allowAudio: Bool = false, model: String? = nil) async -> Bool {
        guard let folder, var item = items.first(where: { $0.id == id }), item.submission?.state != .sent, !sending.contains(id),
              !connection.ended, connection.canWrite, belongs(item, to: connection) else { return false }
        problem = nil
        let first = item.submission == nil
        var files = [WritingClient.Attachment]()
        if item.submission == nil {
            let content: InboxItem.Submission.Content
            if asEpisode, let video = item.video {
                content = .episode(video: video, allowAudio: allowAudio)
            } else {
                let labels = connection.info.library?.labels == true
                let source = item.address.flatMap { URL(string: $0)?.host() } ?? ""
                content = .document(id: item.id.uuidString.lowercased(), title: String(item.title.prefix(300)), body: item.body,
                                    category: labels ? (item.address == nil ? "随手记" : "剪藏") : nil, source: labels ? String(source.prefix(200)) : nil)
            }
            item.staysHere = false
            item.submission = .init(identity: connection.identity, place: connection.route.place, request: "phone-" + item.id.uuidString.lowercased(), content: content, model: asEpisode ? model : nil, state: .asked, at: Date())
        }
        guard let submission = item.submission else { return false }
        if case .document = submission.content {
            for file in item.files {
                guard let data = folder.data(file, of: id) else {
                    problem = "「\(file.name)」缺失或已损坏，没有提交。"
                    return false
                }
                files.append(.init(name: file.name, data: data))
            }
        }
        sending.insert(id)
        defer { sending.remove(id) }
        // Written down first. If the app ends now, the next attempt repeats this very request.
        guard save(item) else { return false }
        do {
            switch submission.content {
            case .document(let document, let title, let body, let category, let source):
                try await connection.writer.create(id: document, request: submission.request, title: title, body: body,
                                                   label: category.map { ($0, source ?? "") }, attachments: files)
            case .episode(let video, let allowAudio):
                item.submission?.task = try await connection.writer.submit(request: submission.request, video: video, allowAudio: allowAudio, model: submission.model)
            }
            item.submission?.state = .sent
            item.submission?.at = Date()
            // The service has the words now. The receipt only says what it was, whoever uses this phone next.
            (item.text, item.remark) = ("", "")
            if case .document(let id, let title, _, let category, let source) = submission.content {
                item.submission = .init(identity: submission.identity, place: submission.place, request: submission.request, content: .document(id: id, title: title, body: "", category: category, source: source), state: .sent, at: Date())
            }
            if item.later == true, case .document(let id, let title, _, _, _) = submission.content {
                connection.set(.later, true, of: ShelfItem(kind: .doc, id: id, title: title, rev: 1, updated: Int(Date().timeIntervalSince1970)))
            }
            // Without this note the item would be asked again, which changes nothing on the service.
            if save(item) { folder.dropFiles(of: item) }
            return true
        } catch {
            if Self.wasNotStored(error, first: first) {
                // Nothing was stored, so the item can be changed and sent anew.
                item.submission = nil
                save(item)
                problem = Self.refusal(error)
            } else {
                problem = if case .refused = error as? ReadingProblem {
                    "服务拒绝了这次核对，不能确定上次有没有存下。内容仍在这台设备上，可以稍后再核对。"
                } else {
                    "没有收到答复，可能已经提交成功。请点「核对」，不会重复提交。"
                }
            }
            await connection.session?.check(error, from: connection)
            return false
        }
    }

    /// A repeated request may be refused although the first one arrived, unless the service looked for the first one before it refused.
    /// A slow upload is answered with 400 before that, so 400 says nothing.
    private static func wasNotStored(_ error: Error, first: Bool) -> Bool {
        switch error as? ReadingProblem {
        case .unreachable, .certificate: first
        // The quota is counted after the first one was looked for. Any other 429 may come from something in front of the service.
        case .refused(429, let reason) where !first: reason == "quota_exhausted"
        case .refused(409, let reason) where !first: reason == "terms_changed"
        case .refused(let status, _): first ? status < 500 || status == 503 : status == 413
        default: false
        }
    }

    static func refusal(_ error: Error) -> String {
        switch error as? ReadingProblem {
        case .refused(403, _): "当前身份不能提交资料，没有提交。"
        case .refused(413, "storage_limit"): "你的存储空间已满，没有提交。请联系管理员提高上限。"
        case .refused(413, _): "超过服务允许的大小，没有提交。"
        case .refused(429, _): "提交次数或空间已用完，没有提交。"
        case .refused(409, "terms_changed"), .refused(409, "episode_terms_changed"): "处理条件变了，没有提交。请重新核对。"
        case .refused(503, _): "服务没有开启节目处理，没有提交。"
        case .unreachable: "连不上服务，没有提交。内容还在这台设备上。"
        default: "没有提交。" + MobileSession.message(error)
        }
    }
}
