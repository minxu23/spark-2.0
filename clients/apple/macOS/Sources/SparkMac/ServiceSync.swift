import Darwin
import Foundation
import SparkCore

/// Receipts identify the last managed copy without storing its contents or personal reading state.
@MainActor final class SyncReceipts {
    struct Receipt: Codable {
        let remote: String
        let revision: Int
        let content: String
        var bundle: ServiceAttachments.Bundle? = nil
        var attachmentFingerprint: String? = nil
        var label: ShelfLabel? = nil
    }
    private let defaults: UserDefaults?
    private var volatile = [String:Receipt]()
    init(_ defaults:UserDefaults?) { self.defaults = defaults }

    /// Receipts go by the place of the library. One that was migrated goes on with those of the library before it,
    /// or everything that was sent would be sent as something new.
    private static func scope(_ location: LibraryLocation) -> String { "spark2.sync-scope." + LibraryWriter.hash(location.storageID) }
    func scope(_ location: LibraryLocation) -> String { defaults?.string(forKey: Self.scope(location)) ?? location.storageID }
    static func follow(_ old: LibraryLocation, to new: LibraryLocation, defaults: UserDefaults) {
        defaults.set(defaults.string(forKey: scope(old)) ?? old.storageID, forKey: scope(new))
    }

    subscript(_ key:String) -> Receipt? {
        get {
            if let data = defaults?.data(forKey:"spark2.sync."+key) {
                return try? JSONDecoder().decode(Receipt.self,from:data)
            }
            return volatile[key]
        }
        set {
            volatile[key] = newValue
            if let newValue { defaults?.set(try? JSONEncoder().encode(newValue),forKey:"spark2.sync."+key) }
        }
    }
}

@MainActor struct ServiceSync {
    struct Outgoing: Equatable, Sendable {
        let id: String
        let title: String
        let body: String
        let label: ShelfLabel
        /// The text with its pictures pointing to the attachments of this sending.
        var placed: String? = nil
        var delivery: String { placed ?? body }

        /// The same article, wherever its pictures were placed.
        func matches(_ other: Outgoing) -> Bool {
            id == other.id && title == other.title && body == other.body && label == other.label
        }

        init(_ article: Article) {
            id = article.id
            title = Self.publicText(article.title)
            label = ShelfLabel(article)
            body = Self.publicText(article.sections.joined(separator:"\n\n"))
        }

        // The legacy library embeds reading notes in the Markdown that supplies sections.
        static func publicText(_ text: String) -> String {
            guard ["[^note-","==","读后感","以前的划线","备注","服务同步附件"].contains(where:text.contains) else {
                return text
            }
            let source = text.replacingOccurrences(of:"\r\n",with:"\n") as NSString
            let full = NSRange(location:0,length:source.length)
            let masked = NSMutableString(string:source as String)
            for match in code.matches(in:source as String,range:full).reversed() {
                let span = source.substring(with:match.range)
                let mask = String(decoding:span.utf16.map { $0 == 10 ? $0 : UInt16(0xE000) },as:UTF16.self)
                masked.replaceCharacters(in:match.range,with:mask)
            }
            let result = NSMutableString(string:source as String)
            for match in personal.matches(in:AddressSigns.hidden(masked as String),range:full).reversed() {
                let quote = match.range(at:1)
                if quote.location != NSNotFound {
                    let clean = source.substring(with:quote)
                        .replacingOccurrences(of:#"\[\^note-[^\]\n]+\]"#,with:"",options:.regularExpression)
                    result.replaceCharacters(in:match.range,with:clean)
                } else {
                    result.deleteCharacters(in:match.range)
                }
            }
            return result as String
        }

        static let code = try! NSRegularExpression(
            pattern:#"(?m)^ {0,3}(\x60{3,})[^\x60\n]*\n[\s\S]*?^ {0,3}\1\x60*[ \t]*$|^ {0,3}(~{3,})[^\n]*\n[\s\S]*?^ {0,3}\2~*[ \t]*$|(\x60+)[^\n]*?\3"#
        )
        private static let personal = try! NSRegularExpression(
            pattern:#"(?m)^ {0,3}#{1,2}[ \t]+(?:读后感|以前的划线|服务同步附件)[ \t#]*(?:\n|\z)[\s\S]*?(?=^#{1,2}[ \t]|\z)|^[ \t]*(?:\[\^note-[^\]\n]+\]:|-[ \t]+备注[：:])[^\n]*(?:\n(?:[ \t]*\n)*(?: {0,3}\t| {4})[^\n]*)*(?:\n|\z)|\[\^note-[^\]\n]+\]|(?<!=)==([^= \t\n](?:(?:=?[^=\n])*=?[^= \t\n])?)==(?!=)"#
        )
    }

    struct Download: Identifiable, Sendable {
        let id: String
        let revision: Int
        let title: String
        let body: String
        let attachments: ServiceAttachments
        fileprivate let account: String
        fileprivate let content: String
        var digest: ServiceConnection.Document.Digest? = nil
    }

    struct SavedDownload {
        let path: String
        let attachmentFolder: URL?
    }

    let link: ServiceLink
    let library: LocalLibrary
    let book: SyncReceipts

    private func digest(_ pieces:[String]) -> String {
        LibraryWriter.hash(pieces.map { String($0.utf8.count) + ":" + $0 }.joined())
    }

    private var account: String { account(library.location.storageID) }
    /// What was sent is known by the articles, which keep their names in a migrated library. Downloads go by their files.
    private var sender: String { account(book.scope(library.location)) }

    private func account(_ place: String) -> String {
        var endpoint = URLComponents(url:link.api.endpoint,resolvingAgainstBaseURL:false)
        if let host = endpoint?.host { endpoint?.host = host.lowercased() }
        endpoint?.path = ""
        if let scheme = endpoint?.scheme, endpoint?.port == (scheme == "https" ? 443 : 80) {
            endpoint?.port = nil
        }
        let address = endpoint?.string ?? link.api.endpoint.absoluteString
        return digest([place,address,link.id,link.info.member])
    }

    private func hasEntry(_ name: String, in parent: Int32) throws -> Bool {
        var entry = stat()
        if fstatat(parent,name,&entry,AT_SYMLINK_NOFOLLOW) == 0 { return true }
        guard errno == ENOENT else { throw LibraryIssue.unavailable }
        return false
    }

    // Only replace a verified pending record. Completed records remain plain filenames.
    private static let recordBytes = 1023

    private static func isCopyName(_ name: String) -> Bool {
        name.wholeMatch(of: /.+（服务副本）(（[^（）]*）|_[0-9]{1,3})?\.md/) != nil
    }

    private func pendingNames(_ folder: URL, in parent: Int32) throws -> Set<String> {
        var names = Set<String>()
        for entry in try FileManager.default.contentsOfDirectory(atPath:folder.path) where entry.hasPrefix(".spark2-sync-") {
            guard let record = try? LibraryWriter.read(parent,entry,limit:Self.recordBytes) else { continue }
            let lines = String(decoding:record,as:UTF8.self).components(separatedBy:"\n")
            if lines.count == 3, lines[0] == "pending-v2" { names.insert(lines[1]) }
        }
        return names
    }

    private func reserveCopy(_ value: String, as reservation: String, beside path: String, in parent: Int32,
                             replacing pending: Data? = nil) throws {
        let root = library.location
        try LibraryWriter.requireCurrentParent(root,path:path,matching:parent)
        let original = try pending.map { bytes in
            let fd = openat(parent,reservation,O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { throw LibraryWriter.Conflict() }
            let handle = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
            guard LibraryWriter.ownsStage(parent,reservation,file:fd) else { throw LibraryWriter.Conflict() }
            return (file:handle,bytes:bytes)
        }
        defer { try? original?.file.close() }
        let stage = ".spark2-" + UUID().uuidString + (original == nil ? ".part" : ".bak")
        let fd = openat(parent,stage,O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW_ANY | O_CLOEXEC,0o600)
        guard fd >= 0 else { throw LibraryIssue.unavailable }
        let file = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        defer { try? file.close() }
        let bytes = Data(value.utf8)
        let publication = LibraryWriter.Publication(root:root,path:path,parent:parent,temp:stage,
                                                    name:reservation,file:file) {
            try file.seek(toOffset:0)
            guard try file.read(upToCount:Self.recordBytes + 1) == bytes else { throw LibraryIssue.changed }
        }
        // Publication verifies the same descriptor before and after the rename.
        guard try publication.publish(using:original == nil ? .exclusive : .disk,original:original,prepare:{
            try file.write(contentsOf:bytes)
            try file.synchronize()
        }) else { throw LibraryWriter.Conflict() }
        guard fsync(parent) == 0 else { throw LibraryIssue.unavailable }
    }

    private func header(_ plan: Download) throws -> String {
        let title = plan.title.components(separatedBy:.newlines).joined(separator:" ")
        let encoded = String(decoding:try JSONEncoder().encode(title),as:UTF8.self)
        // A summary keeps what it is, so that no list of episodes or of what is new takes it.
        var what = "kind: 随手记\nsource: \(link.name)"
        if let about = plan.digest, let materialClass = about.materialClass {
            // Quoted for Obsidian. The library takes the quotes off and undoes no escapes, so a name that needs one stays bare.
            let name = about.source.components(separatedBy:.newlines).joined(separator:" ")
            let source = name.contains("\"") || name.contains("\\") ? name : "\"" + name + "\""
            what = "kind: \(about.category)\nsource: \(source)\n资料分类: \(materialClass)"
        }
        return """
        ---
        title: \(encoded)
        \(what)
        sync_revision: \(plan.revision)
        sync_digest: \(LibraryWriter.hash(plan.body))
        ---

        """
    }

    func previewDownload(_ doc: ServiceConnection.Document) throws -> Download {
        guard doc.owner == link.info.member, !doc.archived, let body = doc.body else {
            throw ServiceConnection.Failure(code:403)
        }
        guard !doc.id.isEmpty, doc.rev > 0, !body.contains("\0") else {
            throw ServiceConnection.Failure(code:400)
        }
        let attachments = try ServiceAttachments(received:doc.attachments ?? [])
        return Download(id:doc.id, revision:doc.rev, title:doc.title, body:body, attachments:attachments,
                        account:account, content:digest([doc.title,body,attachments.fingerprint]), digest:doc.digest)
    }

    func confirmDownload(_ preview: Download, separateCopy: Bool = false,
                         authorized: () throws -> Void = {}) async throws -> SavedDownload {
        guard preview.account == account else { throw LibraryIssue.changed }
        let current = try previewDownload(await link.api.read(preview.id))
        guard current.id == preview.id, current.revision == preview.revision, current.content == preview.content else {
            throw ServiceConnection.Failure(code:409)
        }
        try authorized()
        return try store(current,separateCopy:separateCopy)
    }

    @discardableResult func accept(_ doc:ServiceConnection.Document, afterReservation: () throws -> Void = {}) throws -> SavedDownload {
        let plan = try previewDownload(doc)
        guard plan.attachments.items.isEmpty else {
            throw LibraryWriter.Failure("请先预览，再确认下载附件。")
        }
        return try store(plan,separateCopy:false,afterReservation:afterReservation)
    }

    private func store(_ plan: Download, separateCopy: Bool, afterReservation: () throws -> Void = {}) throws -> SavedDownload {
        try Task.checkCancellation()
        let key = separateCopy ? digest([plan.id,String(plan.revision),plan.content,"remote copy"]) : plan.id
        // Copies from before endpoint scoping have no service address to verify ownership against.
        let legacy = digest([account,key]) + ".md"
        let identity = separateCopy ? digest([account,"download copy",key]) : digest([account,"download",key])
        let reservation = ".spark2-sync-" + identity
        // A summary goes beside what it is about.
        let beside = plan.digest.flatMap { about in
            about.materialClass != nil && Subscription.validArchiveComponent(about.source) ? about.category + "/" + about.source + "/" : nil
        }
        let prefix = library.prefix + (beside ?? "笔记/服务同步/")
        let root = library.location
        let (directory, _) = try LibraryWriter.directory(root,prefix + legacy,create:true)
        defer { try? directory.close() }
        let parent = directory.fileDescriptor
        guard flock(parent,LOCK_EX | LOCK_NB) == 0 else { throw LibraryWriter.Conflict() }
        let reserved = try hasEntry(reservation,in:parent)
        // A record of the first kind holds no name: the file was named by the title and the number of the request.
        let marker = "pending-v1\n", namedMarker = "pending-v2\n"
        let record = reserved ? try LibraryWriter.read(parent,reservation,limit:Self.recordBytes) : nil
        let unnamed = record?.starts(with:marker.utf8) == true
        let pending = unnamed || record?.starts(with:namedMarker.utf8) == true
        let name: String
        if unnamed {
            name = LibraryWriter.readableMarkdownName(plan.title,identity:identity)
        } else if pending {
            let lines = String(decoding:record ?? Data(),as:UTF8.self).components(separatedBy:"\n")
            guard lines.count == 3, Subscription.validArchiveComponent(lines[1]), Self.isCopyName(lines[1]) else {
                throw LibraryWriter.Conflict()
            }
            name = lines[1]
        } else if let bytes = record {
            guard let saved = String(data:bytes,encoding:.utf8), Subscription.validArchiveComponent(saved),
                  saved == legacy || saved.hasSuffix(" - " + identity + ".md") || Self.isCopyName(saved),
                  try hasEntry(saved,in:parent) else { throw LibraryWriter.Conflict() }
            name = saved
        } else if try hasEntry(legacy,in:parent) || book[digest([account,"download",prefix + legacy])] != nil {
            name = legacy
        } else {
            // The first name of this title that no file has.
            let stem = String(LibraryWriter.datedArchiveStem(plan.title,day:"00000000").dropFirst(9)) + "（服务副本）"
            // A download that has not finished holds its name too, though no file has it yet.
            let held = try pendingNames(root.folder.appendingPathComponent(prefix),in:parent)
            let names = DistinctName.candidates(stem, time: Date(), identity: identity)
            guard let candidate = try names.first(where: { try !held.contains($0) && !hasEntry($0,in:parent) }) else {
                throw LibraryWriter.Conflict()
            }
            name = candidate
        }
        let path = prefix + name
        let previous: String?
        if try hasEntry(name,in:parent) {
            guard reserved || name == legacy else { throw LibraryWriter.Conflict() }
            let bytes = try LibraryWriter.read(parent,name)
            guard let existing = String(data:bytes,encoding:.utf8) else { throw LibraryWriter.Conflict() }
            previous = existing
        } else {
            guard (!reserved || pending), name != legacy else { throw LibraryWriter.Conflict() }
            previous = nil
        }
        let fileKey = digest([account,"download",path])
        let last = book[fileKey]
        let bundle = plan.attachments.bundle(beside:path)
        let attachmentText = bundle.map { plan.attachments.markdown(for:$0) } ?? ""
        let text = try header(plan) + plan.attachments.placing(plan.body,in:bundle) + attachmentText
        let textHash = LibraryWriter.hash(text)
        guard text.utf8.count <= LocalLibrary.perFile else { throw ServiceConnection.Failure(code:413) }
        let sameText = previous.map { LibraryWriter.hash($0) == textHash } ?? false
        let intent = (unnamed ? marker : namedMarker + name + "\n") + digest([identity,name,String(plan.revision),plan.content,textHash])
        if pending {
            guard record == Data(intent.utf8), last == nil, previous == nil || sameText,
                  book[digest([account,"download",prefix + legacy])] == nil,
                  try !hasEntry(legacy,in:parent) else { throw LibraryWriter.Conflict() }
        }
        guard last.map({ $0.remote == plan.id && $0.revision <= plan.revision }) ?? true else {
            throw LibraryWriter.Conflict()
        }
        if !sameText {
            if let previous {
                guard !separateCopy, let last, last.revision < plan.revision,
                      last.content == LibraryWriter.hash(previous) else { throw LibraryWriter.Conflict() }
            } else if last != nil {
                throw LibraryWriter.Conflict()
            }
        }
        try last?.bundle?.check(in:root,beside:path)
        if sameText {
            try bundle?.check(in:root,beside:path)
            try LibraryWriter.requireCurrentParent(root,path:path,matching:parent)
            if !reserved { try reserveCopy(name,as:reservation,beside:path,in:parent) }
        } else {
            // Attachments were already published before the pending record was created.
            if pending { try bundle?.check(in:root,beside:path) }
            else if let bundle { try plan.attachments.publish(bundle,in:root,beside:path) }
            try LibraryWriter.write(root,path:path,text:text,expected:previous) {
                try Task.checkCancellation()
                try last?.bundle?.check(in:root,beside:path)
                try bundle?.check(in:root,beside:path)
                try LibraryWriter.requireCurrentParent(root,path:path,matching:parent)
                if pending {
                    guard try LibraryWriter.read(parent,reservation,limit:Self.recordBytes) == record else {
                        throw LibraryWriter.Conflict()
                    }
                } else if !reserved {
                    try reserveCopy(previous == nil ? intent : name,as:reservation,beside:path,in:parent)
                    if previous == nil { try afterReservation() }
                }
                try Task.checkCancellation()
            }
        }
        if pending || previous == nil {
            guard try LibraryWriter.read(parent,name) == Data(text.utf8) else { throw LibraryWriter.Conflict() }
            try bundle?.check(in:root,beside:path)
            try reserveCopy(name,as:reservation,beside:path,in:parent,replacing:Data(intent.utf8))
        }
        let attachmentFingerprint = plan.attachments.fingerprint
        book[fileKey] = .init(remote:plan.id,revision:plan.revision,content:textHash,bundle:bundle,
                              attachmentFingerprint:attachmentFingerprint)
        if !separateCopy {
            book[digest([sender,"local:"+path])] = .init(remote:plan.id,revision:plan.revision,content:"",
                                                          attachmentFingerprint:attachmentFingerprint)
        }
        let folder = bundle.map {
            root.folder.appendingPathComponent(path).deletingLastPathComponent().appendingPathComponent($0.folder)
        }
        return SavedDownload(path:path,attachmentFolder:folder)
    }

    /// After a newer summary of a programme is on disk: the older ones downloaded from this service that the service has
    /// put away go to the trash. Nothing goes where the service still keeps it, or where the person has put something
    /// into it. Returns where the new one lies, and what was kept and why.
    func retireOlderSummaries(than saved: SavedDownload, of plan: Download,
                              holds: @MainActor (Article, String, String, LocalLibrary) -> String?,
                              discard: (URL) throws -> Void = PersonalCatalog.trash) async throws -> (path: String, kept: [String]) {
        guard plan.digest?.materialClass == "节目综述", plan.account == account else { return (saved.path, []) }
        let root = library.location
        let fresh = try await LocalLibrary.load(LocalLibrary.scan(root), replacing: library)
        let folder = (saved.path as NSString).deletingLastPathComponent
        guard fresh.articles.contains(where: { $0.isShowSummary && $0.documents.contains { $0.path == saved.path } })
        else { return (saved.path, []) }
        var kept: [String] = [], removed = false
        let older = fresh.articles.filter(\.isShowSummary).flatMap { page in page.documents.map { (page, $0.path) } }
            .filter { $0.1 != saved.path && ($0.1 as NSString).deletingLastPathComponent == folder }
        for (page, path) in older.sorted(by: { $0.1 < $1.1 }) {
            let name = (path as NSString).lastPathComponent, fileKey = digest([account,"download",path])
            guard let receipt = book[fileKey] else { kept.append(name + "（不是从这个服务下载的）"); continue }
            guard receipt.remote != plan.id else { continue }
            // The service keeps one that the person has put something into there. Without an answer it stays too.
            // `read` of the client refuses what is in the trash, which is what is asked about here.
            let answer: ServiceConnection.Document? = try? await link.api.call("read", ["id": receipt.remote])
            guard let there = answer, there.id == receipt.remote else { kept.append(name + "（没能向服务确认）"); continue }
            guard there.archived, there.owner == link.info.member else { kept.append(name + "（服务上仍保留着它）"); continue }
            // Programmes whose names cannot be folders share one, so the folder alone does not say whose it is.
            guard there.digest == plan.digest else { continue }
            try Task.checkCancellation()
            guard let text = try? LibraryWriter.latest(root, path: path) else { continue }
            var reasons = holds(page, path, text, fresh).map { [$0] } ?? []
            if receipt.content != LibraryWriter.hash(text) { reasons.append("你改过正文") }
            guard reasons.isEmpty else { kept.append(name + "（" + reasons.joined(separator: "、") + "）"); continue }
            // Opened first, so that nothing can fail between the move and its records.
            guard let (directory, _) = try? LibraryWriter.directory(root, path, create: false),
                  (try? discard(root.folder.appendingPathComponent(path))) != nil else {
                kept.append(name + "（没能移到废纸篓）"); continue
            }
            defer { try? directory.close() }
            removed = true
            // Its records go with it, so that another download may have its name.
            unlinkat(directory.fileDescriptor, ".spark2-sync-" + digest([account,"download",receipt.remote]), 0)
            book[fileKey] = nil
            book[digest([sender,"local:" + path])] = nil
        }
        // A name that cannot be changed stays as it is; what was kept is still to be told.
        // Renamed only after an older one left, and not while something links to it under the name that it has.
        let linked = fresh.articles.contains { other in
            other.documents.contains { $0.path != saved.path && ShowSummary.links(other.originals[$0.path] ?? $0.markdown, from: $0.path, to: saved.path) }
        }
        return (removed && !linked ? (try? takePlainName(saved.path, of: plan)) ?? saved.path : saved.path, kept)
    }

    /// The new copy takes the name without anything that told it apart, once no other file has that name.
    private func takePlainName(_ path: String, of plan: Download) throws -> String {
        let root = library.location
        let old = (path as NSString).lastPathComponent
        let plain = String(LibraryWriter.datedArchiveStem(plan.title, day: "00000000").dropFirst(9)) + "（服务副本）.md"
        guard old != plain else { return path }
        let (directory, _) = try LibraryWriter.directory(root, path, create: false)
        defer { try? directory.close() }
        let parent = directory.fileDescriptor
        guard flock(parent, LOCK_EX | LOCK_NB) == 0, try !hasEntry(plain, in: parent) else { return path }
        let reservation = ".spark2-sync-" + digest([account,"download",plan.id])
        guard try LibraryWriter.read(parent, reservation, limit: Self.recordBytes) == Data(old.utf8),
              renameatx_np(parent, old, parent, plain, UInt32(RENAME_EXCL)) == 0 else { return path }
        let target = (path as NSString).deletingLastPathComponent + "/" + plain
        do { try reserveCopy(plain, as: reservation, beside: target, in: parent, replacing: Data(old.utf8)) }
        catch {
            // The record and the file go on naming the same.
            _ = renameatx_np(parent, plain, parent, old, UInt32(RENAME_EXCL))
            throw error
        }
        for (scope, prefix) in [(account, ["download"]), (sender, [])] {
            let from = digest([scope] + (prefix.isEmpty ? ["local:" + path] : prefix + [path]))
            let to = digest([scope] + (prefix.isEmpty ? ["local:" + target] : prefix + [target]))
            book[to] = book[from]
            book[from] = nil
        }
        return target
    }

    /// Whether this article already has a copy at this service.
    func hasSent(_ id: String) -> Bool { (book[digest([sender,id])]?.revision ?? 0) > 0 }

    func send(_ article:Article) async throws -> ServiceConnection.Revision {
        try await send(Outgoing(article),attachments:.empty)
    }

    func send(_ plan: Outgoing, attachments: ServiceAttachments = .empty,
              replacingAttachments: Bool = false) async throws -> ServiceConnection.Revision {
        guard !plan.delivery.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty, !plan.delivery.contains("\0"),
              !plan.title.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else {
            throw LibraryWriter.Failure("发送需要标题和正文。")
        }
        let binding = digest([sender,plan.id])
        let receipt = book[binding]
        let key = receipt?.remote ?? binding
        let base = receipt?.revision ?? 0
        let expectedAttachments = attachments.items.isEmpty
            ? receipt?.attachmentFingerprint ?? ServiceAttachments.empty.fingerprint
            : attachments.fingerprint
        var fields = [plan.title,plan.delivery]
        if !attachments.items.isEmpty { fields.append(attachments.fingerprint) }
        let content = digest(fields)
        let label = link.info.canLabel ? plan.label : nil
        if let receipt, receipt.content == content {
            try await verifySend(plan,attachmentFingerprint:expectedAttachments,id:key,revision:base)
            // Sending the text again would end its shares, so only the label travels.
            if let label, label != receipt.label {
                try await link.api.label(key,label)
                var labelled = receipt
                labelled.label = label
                if book[binding]?.revision == base { book[binding] = labelled }
            }
            return .init(id:key,rev:base)
        }
        if base > 0, !attachments.items.isEmpty, !replacingAttachments {
            let current = try await link.api.read(key)
            guard current.owner == link.info.member else { throw ServiceConnection.Failure(code:403) }
            guard current.rev >= base else { throw ServiceConnection.Failure(code:409) }
            let difference = current.rev - base
            guard difference == 0 || difference == 1 else { throw ServiceConnection.Failure(code:409) }
            if difference == 0 {
                guard let wire = current.attachments else { throw ServiceConnection.Failure(code:409) }
                let previous = try ServiceAttachments(received:wire)
                guard receipt?.attachmentFingerprint == previous.fingerprint else {
                    throw ServiceConnection.Failure(code:409)
                }
                let selected = Dictionary(uniqueKeysWithValues:attachments.items.map { ($0.id,$0.sha256) })
                guard previous.items.allSatisfy({ selected[$0.id] == $0.sha256 }) else {
                    throw LibraryWriter.Failure("这次的图片或附件和以前发过的不同。请在预览中勾选「替换以前发过的图片和附件」后再发送。")
                }
            }
            // At base + 1 the put can only replay its original request or fail the revision check.
        }
        // The service refuses a repeated request whose fields differ.
        let request = digest([key,String(base),content] + (label.map { [$0.category,$0.source] } ?? []))
        let revision = try await link.api.save(id:key,base:base,title:plan.title,body:plan.delivery,
                                               request:request,attachments:attachments,label:label)
        guard revision.id == key, revision.rev > base, revision.rev - base == 1 else {
            throw ServiceConnection.Failure(code:409)
        }
        try await verifySend(plan,attachmentFingerprint:expectedAttachments,id:key,revision:revision.rev)
        if let latest = book[binding], latest.revision > revision.rev {
            throw ServiceConnection.Failure(code:409)
        }
        book[binding] = .init(remote:key,revision:revision.rev,content:content,attachmentFingerprint:expectedAttachments,
                              label:label)
        return revision
    }

    private func verifySend(_ plan: Outgoing, attachmentFingerprint: String, id: String, revision: Int) async throws {
        let actual = try await link.api.read(id)
        guard actual.owner == link.info.member, actual.rev == revision,
              actual.body?.utf8.elementsEqual(plan.delivery.utf8) == true, actual.title.utf8.elementsEqual(plan.title.utf8),
              let wire = actual.attachments
        else { throw ServiceConnection.Failure(code:409) }
        let returned = try ServiceAttachments(received:wire)
        guard returned.fingerprint == attachmentFingerprint else { throw ServiceConnection.Failure(code:409) }
    }
}

extension LibraryWriter {
    static func readableMarkdownName(_ title: String, identity: String) -> String {
        let unsafe = CharacterSet.controlCharacters.union(.init(charactersIn:"/\\:*?\"<>|"))
        let clean = title.decomposedStringWithCanonicalMapping.components(separatedBy:unsafe)
            .joined(separator:" ").split(whereSeparator:\.isWhitespace).joined(separator:" ")
        let visible = clean.drop(while:{ $0 == "." || $0 == " " })
        let suffix = " - " + identity + ".md"
        var bytes = 0
        let stem = visible.prefix { character in
            bytes += String(character).utf8.count
            return bytes <= 255 - suffix.utf8.count
        }.trimmingCharacters(in:.whitespacesAndNewlines)
        return (stem.isEmpty ? "未命名" : stem) + suffix
    }
}

extension ServiceLink {
    // A lost submit response is recovered by replay, including across launches.
    func episodeRequest(video:String, audio:Bool, model:String?=nil) -> String {
        LibraryWriter.hash(([id,info.member,video,audio ? "audio":"captions"]+(model.map { [$0] } ?? [])).joined(separator:"/"))
    }
}

extension ServiceSync {
    /// Admit results only for a verified job. A legacy manuscript always wins.
    func importEpisode(_ job:ServiceConnection.Job, title:String, kind:String, feed:Subscription?=nil, published:String="",
                       authorized: @MainActor () -> Bool = { true }) async throws -> LocalLibrary {
        guard job.state == "done", let video = job.video, EpisodeIndex.video(video) == video,
              let summary = job.summary, !summary.isEmpty, let transcript = job.transcript, !transcript.isEmpty,
              let source = job.source, ["youtube","local_asr"].contains(source) else {
            throw LibraryIssue.noReadableFiles
        }
        let fd=open(library.location.folder.path,O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd>=0 else {throw LibraryIssue.changed}
        defer {close(fd)}
        var identity=stat()
        guard fstat(fd,&identity)==0,UInt64(identity.st_ino)==library.location.inode else {throw LibraryIssue.changed}
        guard flock(fd,LOCK_EX | LOCK_NB)==0 else {throw LibraryWriter.Failure("资料库正在更新，请稍后重试。")}
        let fresh = try await LocalLibrary.load(LocalLibrary.scan(library.location),replacing:library)
        let category = kind == "会议" ? "会议":"播客"
        let subscription=feed ?? Subscription(title:link.name,kind:category,url:URL(string:"https://www.youtube.com")!)
        let url = "https://www.youtube.com/watch?v=" + video
        let entry=FeedParser.Entry(title:title,link:url,key:"yt:video:"+video,published:published)
        let index=EpisodeIndex(fresh)
        let saved = index.savedPath(entry,feed:subscription,library:fresh)
        if index.known(entry,feed:subscription) || saved != nil {
            let duplicate = LibraryWriter.Failure("本机已有这期节目，已保留原稿。")
            let key = entry.identityHash(subscription)
            let matches = fresh.articles.filter { $0.meta.feedID == key }
            guard let original = try job.originalTranscript(), matches.count == 1,
                  let path = saved, index.videos[video] == path,
                  let snapshot = matches[0].originals[path],
                  MarkdownIdentity(snapshot).id != nil,
                  TranscriptEvidence.reference(snapshot) == original.link,
                  let target = LibraryAsset.resolve(original.link,from:path),
                  fresh.asset(target) == nil else { throw duplicate }

            // Index matches alone can include legacy URLs or filename guesses.
            let header = snapshot.split(omittingEmptySubsequences:false,whereSeparator:{ $0.isNewline })
                .dropFirst().prefix { $0 != "---" }
            for (field,value) in [("spark_video",video),("spark_subscription_key",key),
                                  ("spark_text_source",source),("url","\""+url+"\"")] {
                let lines = header.filter { line in
                    line.prefix { $0 != ":" }.trimmingCharacters(in:.whitespaces) == field
                }
                guard lines.count == 1, lines.first == Substring(field+": "+value) else { throw duplicate }
            }
            try Task.checkCancellation()
            guard authorized() else { throw CancellationError() }
            let current = try LibraryWriter.latest(fresh.location,path:path)
            guard current.utf8.elementsEqual(snapshot.utf8) else { throw LibraryIssue.changed }
            try original.store(beside:path,in:fresh)
            guard authorized() else { throw CancellationError() }
            return try await LocalLibrary.load(LocalLibrary.scan(fresh.location),replacing:fresh)
        }
        let safeTitle = title.components(separatedBy:.newlines).joined(separator:" ")
        let path = subscription.archivePath(fresh,title:safeTitle,published:published,identity:entry.identity)
        let body = "## 内容摘要（" + link.name + "）\n\n" + summary + "\n\n## 整理稿\n\n" + transcript
        let original = try job.originalTranscript()
        let raw = LibraryWriter.document(safeTitle,kind:subscription.archiveCategory,source:subscription.title,
                                         body:body,link:url,published:published,transcript:original?.link)
        let text = "---\nspark_video: " + video + "\n" + entry.identityField(subscription) + subscription.groupField
            + "spark_subtitles: true\nspark_summary: complete\nspark_text_source: " + source + "\n" + raw.dropFirst(4)
        try Task.checkCancellation()
        guard authorized() else {throw CancellationError()}
        try LibraryWriter.write(fresh.location,path:path,text:text) {
            try original?.store(beside:path,in:fresh)
            try Task.checkCancellation()
            guard authorized() else {throw CancellationError()}
        }
        return try await LocalLibrary.load(LocalLibrary.scan(fresh.location),replacing:fresh)
    }
}
