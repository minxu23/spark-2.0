import Darwin
import Foundation
import SparkCore

struct InvestmentFolder: Identifiable, Sendable {
    /// Name of the directory inside 研究项目. Renaming a project never moves it.
    let id: String
    var project: InvestmentProject
    /// Lines that could not be read. They are skipped and stay in the file.
    var damaged = 0
}

/// A file of which every line is the whole content at one moment. The last one counts.
private protocol InvestmentSavedLine: Codable {
    associatedtype Content: Equatable
    static var file: String { get }
    static var title: String { get }
    var content: Content { get }
}

extension InvestmentPortfolioLine: InvestmentSavedLine {
    fileprivate static var file: String { InvestmentFiles.holdings }
    fileprivate static var title: String { "资产记录" }
    fileprivate var content: InvestmentPortfolio { portfolio }
}

extension InvestmentWorthLine: InvestmentSavedLine {
    fileprivate static var file: String { InvestmentFiles.worth }
    fileprivate static var title: String { "估价记录" }
    fileprivate var content: [String: InvestmentWorth] { holdings }
}

/// Research projects kept in the library: a log and the frozen texts it refers to.
/// Lines are only added, except when passages of a withdrawn material have to be deleted.
struct InvestmentFiles: Sendable {
    struct Edit {
        var items: [InvestmentCommit.Item]
        /// Frozen texts named by the materials in `items`.
        var texts: [String] = []
        /// Materials whose kept passages must also leave the lines written before.
        var forgotten: Set<String> = []
    }

    static let folder = "研究项目"
    static let log = "项目.jsonl"
    static let texts = "原文"
    /// What the person holds. It belongs to no project, so it never leaves with one.
    static let holdings = "持仓.jsonl"
    /// What each holding was thought to be worth, and the cash it returned.
    static let worth = "估价记录.jsonl"
    static let personal: Set = [holdings, worth]
    static let logBytes = 128 * 1024 * 1024
    private static let hex = Set("0123456789abcdef")

    private struct Version: Decodable { let version: Int }

    let location: LibraryLocation
    let prefix: String
    /// Returns the number of bytes written, or -1 with errno set.
    var output: @Sendable (Int32, UnsafeRawBufferPointer) -> Int = { Darwin.write($0, $1.baseAddress, $1.count) }

    init(_ location: LibraryLocation, prefix: String) {
        self.location = location
        self.prefix = prefix
    }

    /// Files that belong to a project. Markdown placed beside them stays an ordinary article.
    static func owns(_ path: String, prefix: String) -> Bool {
        guard path.hasPrefix(prefix + folder + "/") else { return false }
        let parts = path.dropFirst(prefix.count).split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        if parts.count == 2 { return personal.contains(parts[1]) }
        if parts.count == 3 { return isLog(parts[2]) }
        return parts.count == 4 && parts[2] == texts && isText(parts[3])
    }

    /// A sync service may leave a second copy such as「项目 2.jsonl」. Its records count as well.
    private static func isLog(_ name: String) -> Bool { name.hasPrefix("项目") && name.hasSuffix(".jsonl") }

    private static func isText(_ name: String) -> Bool {
        name.count == 68 && name.hasSuffix(".txt") && name.prefix(64).allSatisfy(hex.contains)
    }

    // MARK: Reading

    /// Projects that can be read, and the names of those that cannot.
    func list() throws -> (folders: [InvestmentFolder], unreadable: [String: String]) {
        let base = location.folder.appendingPathComponent(prefix + Self.folder, isDirectory: true)
        guard try LibraryLocation(location.folder) == location else { throw LibraryIssue.changed }
        var info = stat()
        guard lstat(base.path, &info) == 0 else {
            guard errno == ENOENT else { throw LibraryIssue.unavailable }
            return ([], [:])
        }
        var folders: [InvestmentFolder] = []
        var unreadable: [String: String] = [:]
        for name in try FileManager.default.contentsOfDirectory(atPath: base.path).sorted() where !LocalLibrary.excluded(name) {
            try Task.checkCancellation()
            let directory = base.appendingPathComponent(name, isDirectory: true)
            guard lstat(directory.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { continue }
            // One folder that can't be opened must not hide the other projects.
            do {
                guard try FileManager.default.contentsOfDirectory(atPath: directory.path).contains(where: Self.isLog) else { continue }
                folders.append(try load(name))
            }
            catch is CancellationError { throw CancellationError() }
            catch { unreadable[name] = error.localizedDescription }
        }
        return (folders, unreadable)
    }

    func load(_ id: String) throws -> InvestmentFolder {
        let directory = try open(id)
        defer { try? directory.close() }
        return try load(id, in: directory).folder
    }

    // For what a phone hands over, which lives in `PersonalStudies`.

    func openStudy(_ id: String, create: Bool = false) throws -> FileHandle { try open(id, create: create) }

    /// The names of the logs of a project.
    func logNames(_ id: String) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: location.folder.appendingPathComponent(prefix + Self.folder + "/" + id, isDirectory: true).path)
            .filter(Self.isLog).sorted()
    }

    func keep(_ text: String, of project: InvestmentProject) throws {
        let directory = try open(project.id)
        defer { try? directory.close() }
        let texts = try textFolder(directory, create: true)
        defer { try? texts.close() }
        try requireRoom(for: [text], project: project, in: texts)
        _ = try freeze(text, in: texts)
        _ = fsync(texts.fileDescriptor)
    }

    private func path(_ id: String, _ rest: String = "x.md") -> String { prefix + Self.folder + "/" + id + "/" + rest }

    private func open(_ id: String, create: Bool = false) throws -> FileHandle {
        guard !id.isEmpty, !id.contains("/") else { throw LibraryIssue.changed }
        return try LibraryWriter.directory(location, path(id), create: create).0
    }

    private func load(_ id: String, in directory: FileHandle) throws -> (folder: InvestmentFolder, torn: Bool) {
        let place = location.folder.appendingPathComponent(prefix + Self.folder + "/" + id, isDirectory: true)
        let names = try FileManager.default.contentsOfDirectory(atPath: place.path).filter(Self.isLog)
        var commits: [InvestmentCommit] = []
        var damaged = 0
        var torn = false
        let decoder = JSONDecoder()
        for name in names.sorted() {
            let data = try LibraryWriter.read(directory.fileDescriptor, name, limit: Self.logBytes)
            for line in data.split(separator: 0x0A) {
                let commit = try? decoder.decode(InvestmentCommit.self, from: line)
                // A newer version may have changed what a line holds, so that it can't be decoded as a commit.
                guard (commit?.version ?? (try? decoder.decode(Version.self, from: line).version) ?? 1) == 1 else {
                    throw LibraryWriter.Failure("这个项目由更新版本的 Spark 写入，请更新后再打开。")
                }
                guard let commit else { damaged += 1; continue }
                commits.append(commit)
            }
            if name == Self.log, let last = data.last, last != 0x0A { torn = true }
        }
        let ordered = commits.enumerated().sorted { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }.map(\.element)
        guard let project = InvestmentProject(id: id, commits: ordered) else {
            throw LibraryWriter.Failure("项目文件里没有可读取的项目信息。原文件没有改动。")
        }
        return (InvestmentFolder(id: id, project: project, damaged: damaged), torn)
    }

    /// Returns nil when the text is missing or no longer matches its name.
    func text(_ id: String, _ digest: String) -> String? {
        guard let directory = try? open(id) else { return nil }
        defer { try? directory.close() }
        return text(digest, in: directory)
    }

    private func text(_ digest: String, in directory: FileHandle) -> String? {
        guard Self.isText(digest + ".txt"), let folder = try? textFolder(directory, create: false) else { return nil }
        defer { try? folder.close() }
        guard let data = try? LibraryWriter.read(folder.fileDescriptor, digest + ".txt", limit: InvestmentLimits.textBytes),
              let text = String(data: data, encoding: .utf8), InvestmentText.digest(text) == digest else { return nil }
        return text
    }

    private func textFolder(_ directory: FileHandle, create: Bool) throws -> FileHandle {
        if create, mkdirat(directory.fileDescriptor, Self.texts, 0o700) != 0, errno != EEXIST { throw LibraryIssue.unavailable }
        let fd = openat(directory.fileDescriptor, Self.texts, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { throw LibraryIssue.changed }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    // MARK: Writing

    func create(_ info: InvestmentInfo, items: [InvestmentCommit.Item] = [], at now: Int) throws -> InvestmentFolder {
        let invalid = CharacterSet(charactersIn: "/\\:").union(.controlCharacters).union(.newlines)
        var name = info.name.components(separatedBy: invalid).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        while name.hasPrefix(".") { name.removeFirst() }
        name = String(name.prefix(40)).trimmingCharacters(in: .whitespaces)
        let base = name.isEmpty ? "项目" : name
        let names = DistinctName.candidates(base, end: "", time: Date(timeIntervalSince1970: TimeInterval(now)),
                                            identity: UUID().uuidString)
        guard let id = names.first(where: { !LibraryWriter.occupied(location, prefix + Self.folder + "/" + $0) }) else {
            throw DistinctName.taken()
        }
        let directory = try open(id, create: true)
        defer { try? directory.close() }
        let commit = InvestmentCommit(at: now, items: [.init(project: info)] + items)
        // A log that is already there belongs to someone else, and nothing is removed then.
        let file = try openLog(directory, flags: O_CREAT | O_EXCL)
        defer { try? file.close() }
        do {
            try append(commit, to: file, torn: false)
            _ = fsync(directory.fileDescriptor)
        } catch {
            // Only the entries made above. A directory that holds anything else stays.
            _ = unlinkat(directory.fileDescriptor, Self.log, 0)
            _ = rmdir(location.folder.appendingPathComponent(prefix + Self.folder + "/" + id).path)
            throw error
        }
        return try load(id, in: directory).folder
    }

    /// Runs one read, check and append while holding the project's lock, so two windows cannot overwrite each other.
    func change(_ id: String, at now: Int, _ body: (InvestmentProject, (InvestmentMaterial) -> String?) throws -> Edit) throws -> InvestmentFolder {
        let directory = try open(id)
        defer { try? directory.close() }
        let file = try openLog(directory, flags: O_CREAT)
        defer { try? file.close() }
        try lock(file)
        guard LibraryWriter.ownsStage(directory.fileDescriptor, Self.log, file: file.fileDescriptor) else { throw LibraryIssue.changed }
        let current = try load(id, in: directory)
        var folder = current.folder
        let edit = try body(folder.project) { text($0.digest, in: directory) }
        guard !edit.items.isEmpty else { return folder }
        try LibraryWriter.requireCurrentParent(location, path: path(id), matching: directory.fileDescriptor)

        // Commits are read back in order of time. A clock that was set back, or another device that runs ahead,
        // must not move this one before what it builds on. The records inside keep the real time.
        let commit = InvestmentCommit(at: max(now, folder.project.latest), items: edit.items)
        var written: [String] = []
        var replaced: FileHandle?
        defer { try? replaced?.close() }
        do {
            if !edit.texts.isEmpty {
                let texts = try textFolder(directory, create: true)
                defer { try? texts.close() }
                try requireRoom(for: edit.texts, project: folder.project, in: texts)
                for text in edit.texts {
                    if try freeze(text, in: texts) { written.append(InvestmentText.digest(text)) }
                }
                _ = fsync(texts.fileDescriptor)
            }
            if edit.forgotten.isEmpty { try append(commit, to: file, torn: current.torn) }
            else { replaced = try replace(edit.forgotten, adding: commit, in: directory, id) }
        } catch {
            discard(written, in: directory)
            throw error
        }
        folder.project.apply(commit)
        // A withdrawn text goes as soon as no other material in this project uses the same bytes.
        let used = Set(folder.project.materials.values.filter(\.available).map(\.digest))
        discard(folder.project.materials.values.map(\.digest).filter { !used.contains($0) }, in: directory)
        return folder
    }

    // MARK: Holdings

    /// Nil when nothing was ever saved.
    func portfolio() throws -> InvestmentPortfolio? { try saved(InvestmentPortfolioLine.self) }
    func worth() throws -> [String: InvestmentWorth]? { try saved(InvestmentWorthLine.self) }

    private func saved<Line: InvestmentSavedLine>(_ type: Line.Type) throws -> Line.Content? {
        var info = stat()
        guard lstat(location.folder.appendingPathComponent(prefix + Self.folder + "/" + type.file).path, &info) == 0 else {
            guard errno == ENOENT else { throw LibraryIssue.unavailable }
            return nil
        }
        let directory = try LibraryWriter.directory(location, prefix + Self.folder + "/x.md", create: false).0
        defer { try? directory.close() }
        return try saved(type, in: directory).content
    }

    private func saved<Line: InvestmentSavedLine>(_ type: Line.Type, in directory: FileHandle) throws -> (content: Line.Content?, torn: Bool) {
        let data = try LibraryWriter.read(directory.fileDescriptor, type.file, limit: Self.logBytes)
        let lines = data.split(separator: 0x0A)
        guard !lines.isEmpty else { return (nil, false) }
        for line in lines.reversed() {
            if let version = try? JSONDecoder().decode(Version.self, from: line), version.version != 1 {
                throw LibraryWriter.Failure(type.title + "由更新版本的 Spark 写入，请更新后再打开。")
            }
            if let found = try? JSONDecoder().decode(type, from: line) { return (found.content, data.last != 0x0A) }
        }
        throw LibraryWriter.Failure(type.title + "文件无法读取。原文件没有改动。")
    }

    /// Saves only when nothing else was saved since `expected` was read.
    func save(_ portfolio: InvestmentPortfolio, expected: InvestmentPortfolio?, at now: Int) throws {
        try save(InvestmentPortfolioLine(at: now, portfolio: portfolio), expected: expected)
    }

    func save(_ worth: [String: InvestmentWorth], expected: [String: InvestmentWorth]?, at now: Int) throws {
        try save(InvestmentWorthLine(at: now, holdings: worth), expected: expected)
    }

    private func save<Line: InvestmentSavedLine>(_ line: Line, expected: Line.Content?) throws {
        let directory = try LibraryWriter.directory(location, prefix + Self.folder + "/x.md", create: true).0
        defer { try? directory.close() }
        let file = try openLog(directory, flags: O_CREAT, name: Line.file)
        defer { try? file.close() }
        try lock(file)
        guard LibraryWriter.ownsStage(directory.fileDescriptor, Line.file, file: file.fileDescriptor) else { throw LibraryIssue.changed }
        let current = try saved(Line.self, in: directory)
        guard current.content == expected else { throw LibraryWriter.Failure(Line.title + "刚在别处改过。请重新打开这一页再修改。") }
        try append(line, to: file, torn: current.torn)
    }

    func openLog(_ directory: FileHandle, flags: Int32, name: String = InvestmentFiles.log) throws -> FileHandle {
        let fd = openat(directory.fileDescriptor, name, O_RDWR | O_APPEND | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC | flags, 0o600)
        guard fd >= 0 else {
            throw LibraryWriter.Failure("项目文件无法写入。请检查磁盘空间和文件夹权限。")
        }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    func lock(_ file: FileHandle) throws {
        for _ in 0..<60 {
            if flock(file.fileDescriptor, LOCK_EX | LOCK_NB) == 0 { return }
            if errno == EINTR { continue }
            // Some network volumes have no locks. The size check before writing still applies.
            if errno == ENOTSUP || errno == EOPNOTSUPP { return }
            guard errno == EWOULDBLOCK else { throw LibraryIssue.unavailable }
            usleep(50_000)
        }
        throw LibraryWriter.Failure("项目正在被另一个窗口写入，请稍后重试。")
    }

    private func append(_ commit: some Encodable, to file: FileHandle, torn: Bool) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        try append(line: try encoder.encode(commit), to: file, torn: torn)
    }

    /// A line as it is, so that a line of a phone loses nothing that this Spark does not know yet.
    func append(line: Data, to file: FileHandle, torn: Bool) throws {
        // An unfinished last line is closed off first, so it can never swallow the new one.
        let bytes = Data(torn ? "\n".utf8 : "".utf8) + line + Data("\n".utf8)
        let fd = file.fileDescriptor
        // A second name in the sync folder of 1.0 gets the new line as well, which is what its next sync would copy.
        var before = stat()
        guard fstat(fd, &before) == 0, before.st_mode & S_IFMT == S_IFREG else { throw LibraryIssue.changed }
        guard Int(before.st_size) + bytes.count <= Self.logBytes else { throw InvestmentProblem(413, "project_limit") }
        do { try write(bytes, to: fd) } catch {
            _ = ftruncate(fd, before.st_size)
            _ = fsync(fd)
            throw error
        }
    }

    /// Writes the logs again without the passages of these materials. The caller holds the lock of the main log, and
    /// another window that waits for it notices that the file was replaced. Returns the new main log, locked as well.
    private func replace(_ materials: Set<String>, adding commit: InvestmentCommit, in directory: FileHandle, _ id: String) throws -> FileHandle? {
        let place = location.folder.appendingPathComponent(prefix + Self.folder + "/" + id, isDirectory: true)
        // The main log comes last: with it the material counts as withdrawn.
        let names = try FileManager.default.contentsOfDirectory(atPath: place.path).filter { Self.isLog($0) && $0 != Self.log } + [Self.log]
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var main: FileHandle?
        for name in names {
            var before = stat(), now = stat()
            guard fstatat(directory.fileDescriptor, name, &before, AT_SYMLINK_NOFOLLOW) == 0 else { throw LibraryIssue.changed }
            let data = try LibraryWriter.read(directory.fileDescriptor, name, limit: Self.logBytes)
            var result = Data()
            for line in data.split(separator: 0x0A) {
                result += Self.without(materials, line) + Data("\n".utf8)
            }
            if name == Self.log { result += try encoder.encode(commit) + Data("\n".utf8) }
            else if result == data { continue }
            guard result.count <= Self.logBytes else { throw InvestmentProblem(413, "project_limit") }
            let temp = ".spark2-" + UUID().uuidString + ".part"
            let fd = openat(directory.fileDescriptor, temp, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW_ANY | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw LibraryWriter.Failure("项目文件无法写入。请检查磁盘空间和文件夹权限。") }
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            do {
                try write(result, to: fd)
                if name == Self.log { try lock(file) }
                // Sync services and volumes without locks can still have added something since it was read.
                guard fstatat(directory.fileDescriptor, name, &now, AT_SYMLINK_NOFOLLOW) == 0, now.st_ino == before.st_ino, now.st_size == before.st_size,
                      now.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec, now.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec,
                      renameat(directory.fileDescriptor, temp, directory.fileDescriptor, name) == 0 else { throw LibraryIssue.changed }
            } catch {
                _ = unlinkat(directory.fileDescriptor, temp, 0)
                throw error
            }
            if name == Self.log { main = file }
        }
        _ = fsync(directory.fileDescriptor)
        return main
    }

    /// Every other line, also one that can't be read, stays as it is.
    private static func without(_ materials: Set<String>, _ line: Data) -> Data {
        guard var commit = try? JSONSerialization.jsonObject(with: line) as? [String: Any], var items = commit["items"] as? [[String: Any]] else { return line }
        var changed = false
        for index in items.indices {
            guard var material = items[index]["material"] as? [String: Any], let id = material["id"] as? String, materials.contains(id),
                  material.removeValue(forKey: "excerpts") != nil else { continue }
            items[index]["material"] = material
            changed = true
        }
        guard changed else { return line }
        commit["items"] = items
        return (try? JSONSerialization.data(withJSONObject: commit, options: [.sortedKeys, .withoutEscapingSlashes])) ?? line
    }

    private func write(_ bytes: Data, to fd: Int32) throws {
        try bytes.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let count = output(fd, UnsafeRawBufferPointer(rebasing: buffer[offset...]))
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else {
                    throw LibraryWriter.Failure(errno == ENOSPC ? "磁盘空间不足，这次没有保存。已有内容不受影响。"
                                                : "写入失败，这次没有保存。已有内容不受影响。")
                }
                offset += count
            }
        }
        guard fsync(fd) == 0 else { throw LibraryWriter.Failure("写入失败，这次没有保存。已有内容不受影响。") }
    }

    private func requireRoom(for texts: [String], project: InvestmentProject, in folder: FileHandle) throws {
        guard texts.allSatisfy({ $0.utf8.count <= InvestmentLimits.textBytes }) else {
            throw LibraryWriter.Failure("这份材料的正文超过 2 MB，不能放入项目。可以只摘录需要的部分。")
        }
        guard size(project, in: folder) + texts.reduce(0, { $0 + $1.utf8.count }) <= InvestmentLimits.totalTextBytes else {
            throw InvestmentProblem(413, "project_limit")
        }
    }

    private func size(_ project: InvestmentProject, in folder: FileHandle) -> Int {
        Set(project.materials.values.filter(\.available).map(\.digest)).reduce(0) { sum, digest in
            var info = stat()
            return fstatat(folder.fileDescriptor, digest + ".txt", &info, AT_SYMLINK_NOFOLLOW) == 0 ? sum + Int(info.st_size) : sum
        }
    }

    func textBytes(_ project: InvestmentProject) -> Int {
        guard let directory = try? open(project.id) else { return 0 }
        defer { try? directory.close() }
        guard let folder = try? textFolder(directory, create: false) else { return 0 }
        defer { try? folder.close() }
        return size(project, in: folder)
    }

    /// Returns false when the same text is already there.
    private func freeze(_ text: String, in folder: FileHandle) throws -> Bool {
        let name = InvestmentText.digest(text) + ".txt"
        let bytes = Data(text.utf8)
        var info = stat()
        if fstatat(folder.fileDescriptor, name, &info, AT_SYMLINK_NOFOLLOW) == 0 {
            if (try? LibraryWriter.read(folder.fileDescriptor, name, limit: InvestmentLimits.textBytes)) == bytes { return false }
            guard info.st_mode & S_IFMT == S_IFREG, unlinkat(folder.fileDescriptor, name, 0) == 0 else { throw LibraryIssue.changed }
        }
        let temp = ".spark2-" + UUID().uuidString + ".part"
        let fd = openat(folder.fileDescriptor, temp, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW_ANY | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw LibraryWriter.Failure("无法保存材料正文。请检查磁盘空间和文件夹权限。") }
        defer { close(fd) }
        do {
            try write(bytes, to: fd)
            guard renameatx_np(folder.fileDescriptor, temp, folder.fileDescriptor, name, UInt32(RENAME_EXCL)) == 0 else {
                throw LibraryIssue.changed
            }
        } catch {
            _ = unlinkat(folder.fileDescriptor, temp, 0)
            throw error
        }
        return true
    }

    private func discard(_ digests: [String], in directory: FileHandle) {
        guard !digests.isEmpty, let folder = try? textFolder(directory, create: false) else { return }
        defer { try? folder.close() }
        for digest in Set(digests) where Self.isText(digest + ".txt") { _ = unlinkat(folder.fileDescriptor, digest + ".txt", 0) }
    }
}
