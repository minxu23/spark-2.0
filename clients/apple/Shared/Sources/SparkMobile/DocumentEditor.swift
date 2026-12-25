import Foundation
import Observation
import SparkCore

/// Changes one of the person's own articles. Nothing reaches the service before the person saves,
/// and a version that came in between is never replaced without asking.
@MainActor @Observable public final class DocumentEditor: Identifiable {
    public let id: String
    public var title = "" { didSet { if title != oldValue { touched() } } }
    public var body = "" { didSet { if body != oldValue { touched() } } }
    public private(set) var loading = false
    public private(set) var ready = false
    public private(set) var saving = false
    public private(set) var problem: String?
    /// Another device saved this since it was opened here.
    public private(set) var conflict: DocumentContent?
    /// The article is in the trash or gone, so its unsaved changes can only become an article of their own.
    public private(set) var isOrphan = false
    /// A copy of a report would open for people who may not see what it quotes.
    public private(set) var isReport = false
    /// Its text must not be shown, but the person may delete it.
    public private(set) var isLocked = false
    /// The words on the screen are those of an earlier time that were not saved.
    public private(set) var isResumed = false
    /// The request went out, but no answer came.
    public private(set) var uncertain = false
    /// Saved. Holds the article to show, which is a new one after `saveCopy`.
    public private(set) var saved: ShelfItem.Key?

    @ObservationIgnored private weak var connection: Connection?
    @ObservationIgnored private var content: DocumentContent?
    @ObservationIgnored private var base = 0
    @ObservationIgnored private var sent: Draft.Attempt?
    @ObservationIgnored private var copy: Draft.Copy?
    /// The digest of the text that has the revision `base`.
    @ObservationIgnored private var origin: String?
    @ObservationIgnored private var keeping: Task<Void, Never>?
    @ObservationIgnored private var filling = false
    /// The draft that this editor opened or wrote last.
    @ObservationIgnored private var kept: Draft.Text?

    init(id: String, connection: Connection) {
        (self.id, self.connection) = (id, connection)
        connection.editors.add(self)
    }

    private var text: Draft.Text { .init(title: title, body: body) }
    private var original: Draft.Text? { content.map { .init(title: $0.title, body: $0.body ?? "") } }
    public var isChanged: Bool { ready && text != original }
    /// Nobody else writes in the library of this phone, but the text of a web page may arrive during the editing.
    public var isLocal: Bool { connection?.isLocal == true }
    public var draftProblem: String? { connection?.drafts.problem }

    /// What saving does to the sharing. The stored revision knows best.
    public var plan: SharedEditAction {
        guard let connection, let content else { return .readOnly }
        return SharedEditPolicy.plan(owner: content.owner, member: connection.info.member, shared: content.shared, paired: connection.info.paired, service: connection.service)
    }

    public func open() async {
        guard let connection, !connection.ended, !ready, !loading else { return }
        (loading, problem, isLocked) = (true, nil, false)
        defer { loading = false }
        do {
            let now = try await connection.client.content(id)
            if connection.info.reports?.isSupported == true, !now.archived {
                do { _ = try await connection.client.report(id); isReport = true } catch ReadingProblem.refused(404, _) { isReport = false }
            } else {
                isReport = connection.listed(ShelfItem(kind: .doc, id: id, title: "", rev: 0, updated: 0)).category == "报告"
            }
            guard !connection.ended else { return }
            guard now.owner == connection.info.member, !now.archived, connection.canWrite else {
                if now.owner == connection.info.member, rescue(now, connection) { return }
                return problem = "这篇现在不能在这里修改。"
            }
            let draft = connection.drafts.draft(id)
            kept = draft?.text
            fill(draft?.text ?? .init(title: now.title, body: now.body ?? ""))
            (base, sent, origin, copy) = (draft?.base ?? now.rev, draft?.sent, draft?.origin, draft?.copy)
            compare(with: now)
            ready = true
            isResumed = draft != nil && conflict == nil && isChanged
        } catch {
            if case .refused(404, _) = error as? ReadingProblem, rescue(nil, connection) { return }
            problem = MobileSession.message(error)
            await connection.session?.check(error, from: connection)
        }
    }

    /// Shows the unsaved changes of an article that cannot be changed any more.
    private func rescue(_ now: DocumentContent?, _ connection: Connection) -> Bool {
        guard let draft = connection.drafts.draft(id) else { return false }
        isReport = isReport || draft.isReport != false
        if now == nil, isReport {
            problem = "这份报告现在打不开，没保存的修改先锁着。能打开时再接着改，也可以现在删掉。"
            isLocked = true
            return true
        }
        fill(draft.text)
        (content, base, sent, isOrphan, ready) = (now, draft.base, nil, true, true)
        (origin, copy) = (draft.origin, draft.copy)
        return true
    }

    private func fill(_ text: Draft.Text) {
        filling = true
        (title, body) = (text.title, text.body)
        filling = false
    }

    /// Learns from the stored version whether an attempt without an answer arrived.
    private func compare(with now: DocumentContent) {
        let stored = Draft.Text(title: now.title, body: now.body ?? ""), before = original
        content = now
        // The article may only have been shared since. Its words are what counts.
        if sent?.text == stored || before == stored { (base, origin) = (now.rev, stored.digest) }
        if stored == text {
            (base, origin) = (now.rev, stored.digest)
            connection?.drafts.remove(id)
        }
        (sent, uncertain) = (nil, false)
        conflict = base == now.rev && origin ?? stored.digest == stored.digest ? nil : now
        if conflict == nil { origin = stored.digest }
    }

    private func touched() {
        guard !filling, ready else { return }
        // Not put off by further typing, so at most a second is ever missing.
        guard keeping == nil else { return }
        keeping = Task { [weak self] in
            guard (try? await Task.sleep(for: .seconds(1))) != nil else { return }
            self?.keep()
        }
    }

    /// Keeps what is not saved yet, also when the app is put away.
    /// False when it is only in memory.
    @discardableResult public func keep() -> Bool {
        keeping?.cancel()
        keeping = nil
        guard ready, saved == nil, let connection, !connection.ended else { return true }
        if isChanged || sent != nil {
            let draft = Draft(id: id, base: base, text: text, sent: sent, updated: Date(), isReport: isReport, origin: origin, copy: copy)
            if let old = connection.drafts.draft(id), (old.text, old.base, old.sent, old.copy) == (draft.text, base, sent, copy), old.origin == origin, connection.drafts.problem == nil { return true }
            kept = draft.text
            return connection.drafts.keep(draft)
        } else {
            // The same article may be open in another window, whose words are not this editor's to drop.
            if let own = kept, let draft = connection.drafts.draft(id), draft.text == own { connection.drafts.remove(id) }
            kept = nil
            return true
        }
    }

    public func discard() {
        keeping?.cancel()
        keeping = nil
        connection?.drafts.remove(id)
        (ready, isLocked) = (false, false)
    }

    private static let sharingChanged = "这篇的共享范围刚刚变过，还没有保存。请再点一次「保存」。"

    private var fault: String? {
        if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "请先写标题。" }
        if body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "正文不能为空。不要这篇的话，可以移到废纸篓。" }
        if title.unicodeScalars.count > 500 { return "标题不能超过 500 字。" }
        if body.unicodeScalars.count > 8_000_000 { return "正文太长，服务存不下。" }
        return nil
    }

    /// The person has seen what this does to the sharing.
    public func save() async {
        guard let connection, connection.canWrite, ready, !saving, !isOrphan, conflict == nil else { return }
        problem = fault
        guard problem == nil else { return }
        saving = true
        defer { saving = false }
        let text = text
        do {
            if let sent, sent.text != text {
                // The earlier words may have arrived. Only the stored version tells.
                let now = try await connection.client.content(id), known = plan
                guard !connection.ended else { return }
                compare(with: now)
                guard conflict == nil else { keep(); return }
                guard plan == known else { return problem = Self.sharingChanged }
            }
            let attempt = sent ?? Draft.Attempt(request: "phone-edit-" + UUID().uuidString.lowercased(), base: base, text: text)
            // Written down first. If the app ends now, the next look at the stored version tells what happened.
            sent = attempt
            keep()
            let rev = try await connection.writer.save(id: id, base: attempt.base, request: attempt.request, title: text.title, body: text.body)
            await finish(.init(kind: .doc, id: id), title: text.title, rev: rev, connection)
        } catch {
            await failed(error, connection)
        }
    }

    /// Leaves the article and its sharing alone, and stores these words as a private article of their own.
    public func saveCopy() async {
        guard let connection, connection.canWrite, ready, !saving, !isReport else { return }
        problem = fault
        guard problem == nil else { return }
        saving = true
        defer { saving = false }
        let text = Draft.Text(title: String(String.UnicodeScalarView(title.unicodeScalars.prefix(490))) + "（副本）", body: body)
        // The same words again are the same article, also after a lost reply.
        let digest = text.digest, new = copy.flatMap { $0.text == digest ? $0.id : nil } ?? UUID().uuidString.lowercased()
        copy = Draft.Copy(id: new, text: digest)
        // Written down first, as in `save`.
        keep()
        let item = connection.listed(ShelfItem(kind: .doc, id: id, title: title, rev: 0, updated: 0))
        do {
            var files = [WritingClient.Attachment]()
            for file in content?.attachments ?? [] {
                guard let data = Data(base64Encoded: file.data), SparkTransport.fingerprint(data) == file.sha256 else {
                    return problem = "附件「\(file.name)」已损坏，没有另存。"
                }
                files.append(.init(name: file.name, data: data))
            }
            let label = connection.info.library?.labels == true ? item.category.map { ($0, item.source ?? "") } : nil
            try await connection.writer.create(id: new, request: "phone-copy-" + new, title: text.title, body: text.body,
                                               label: label.map { (category: $0.0, source: $0.1) }, attachments: files, of: connection.isLocal ? id : nil)
            await finish(.init(kind: .doc, id: new), title: text.title, rev: 1, connection)
        } catch ReadingProblem.lost {
            problem = "没有收到答复，副本可能已经存好。再点一次「另存为副本」核对，不会重复。"
        } catch {
            problem = "没有另存。" + MobileSession.message(error)
            await connection.session?.check(error, from: connection)
        }
    }

    /// Leaves the words of an earlier time for the stored ones.
    public func dropDraft() {
        guard let original, conflict == nil, !saving, !isOrphan else { return }
        fill(original)
        (isResumed, sent, copy) = (false, nil, nil)
        keep()
    }

    /// Goes on from the stored version with the words of this phone.
    public func keepMine() {
        guard let conflict else { return }
        (base, self.conflict, sent) = (conflict.rev, nil, nil)
        origin = Draft.Text(title: conflict.title, body: conflict.body ?? "").digest
        keep()
    }

    public func takeTheirs() {
        guard let conflict else { return }
        fill(.init(title: conflict.title, body: conflict.body ?? ""))
        (base, self.conflict, sent) = (conflict.rev, nil, nil)
        origin = Draft.Text(title: conflict.title, body: conflict.body ?? "").digest
        connection?.drafts.remove(id)
    }

    private func finish(_ key: ShelfItem.Key, title: String, rev: Int, _ connection: Connection) async {
        keeping?.cancel()
        keeping = nil
        guard !connection.ended else { return }
        saved = key
        connection.drafts.remove(id)
        await connection.changed(key, title: title, rev: rev)
    }

    private func failed(_ error: Error, _ connection: Connection) async {
        switch error as? ReadingProblem {
        case .lost:
            uncertain = true
            problem = "没有收到答复，可能已经保存成功。再点一次「保存」核对，不会重复保存。"
        case .refused(409, _):
            // Nothing was stored by this attempt.
            sent = nil
            do {
                let now = try await connection.client.content(id)
                guard !connection.ended else { return }
                compare(with: now)
                // The words are there already.
                if text == original { return await finish(.init(kind: .doc, id: id), title: title, rev: now.rev, connection) }
                problem = now.archived ? (isReport ? "这份报告已被移到废纸篓。请先恢复。" : "这篇已被移到废纸篓。请先恢复，或另存为副本。") : conflict == nil ? Self.sharingChanged : nil
            } catch {
                problem = "没有保存，另一台设备刚改过这篇。" + MobileSession.message(error)
            }
        case .unreachable where !uncertain:
            sent = nil
            problem = "连不上服务，没有保存。修改已留在这台设备上。"
        case .refused(413, "storage_limit"):
            sent = nil
            problem = "你的存储空间已满，没有保存。请联系管理员提高上限。修改已留在这台设备上。"
        case .refused(413, _):
            sent = nil
            problem = "超过服务允许的大小，没有保存。修改已留在这台设备上。"
        case .refused(400..<500, _):
            sent = nil
            problem = "没有保存。" + MobileSession.message(error) + "修改已留在这台设备上。"
        default: problem = "不能确定有没有保存。" + MobileSession.message(error) + "修改已留在这台设备上。"
        }
        keep()
        // The other message says that it was not kept.
        if draftProblem != nil { problem = problem?.replacing("修改已留在这台设备上。", with: "") }
        await connection.session?.check(error, from: connection)
    }
}

extension ReaderPage {
    /// Only the person's own article, as it was read last.
    public var canEdit: Bool {
        guard let connection, let document, item.kind == .doc, connection.canWrite else { return false }
        return document.owner == connection.info.member
    }

    public var isShared: Bool { document?.shared != false }

    /// Changes from an earlier time that were not saved.
    public var hasDraft: Bool { connection?.drafts.draft(item.id) != nil }

    /// Another article of the same connection.
    public func sibling(_ key: ShelfItem.Key) -> ReaderPage? { connection?.page(kind: key.kind, id: key.id, title: "", updated: 0) }

    public func editor() -> DocumentEditor? { connection?.editor(item.id) }

    /// The row of the lists that goes into the trash with this page.
    public var leaving: ShelfItem {
        var row = item
        row.shared = isShared
        guard let connection else { return row }
        if let joint = connection.joint, let there = joint.guests?.row(item.key.away) {
            row = there
            if joint.localID(of: row) != nil { row.away = .version }
        } else if let later = connection.guests?.meld.twins[item.id]?.later {
            row = later
            row.away = .version
        }
        return row
    }

    /// Moves the article into the trash. Nil when that worked, or why it did not.
    public func archive() async -> String? {
        guard let connection, let document, canEdit else { return "这篇现在不能移到废纸篓。" }
        // The other one of the same article goes too, or it would take the free place on the list or be on no list at all.
        let row = leaving
        if row.away != nil {
            let problem = await (connection.joint ?? connection).archive([row])
            if problem != nil { await read() }
            return problem
        }
        if let problem = await connection.setArchived(true, id: item.id, rev: document.rev) {
            await read()
            return problem
        }
        return nil
    }
}

extension Connection {
    public func editor(_ id: String) -> DocumentEditor { DocumentEditor(id: id, connection: self) }

    /// Reads the trash again.
    public func loadTrash() async { await trash.load() }

    /// Returns what went wrong.
    public func setArchived(_ archived: Bool, id: String, rev: Int) async -> String? {
        if let problem = await move(archived, id: id, rev: rev) { return problem }
        await refreshLists()
        return nil
    }

    /// The lists are still to be read again. After a lost reply the article itself tells what happened.
    func move(_ archived: Bool, id: String, rev: Int) async -> String? {
        guard canWrite else { return "当前身份不能这样做。" }
        let key = ShelfItem.Key(kind: .doc, id: id)
        do {
            do {
                try await writer.setArchived(archived, id: id, rev: rev)
            } catch let error as ReadingProblem where error == .lost || error.isConflict {
                guard try await client.content(id).archived == archived else {
                    return error == .lost ? "没有收到答复，请重试。" : "这篇刚刚改过，没有移动。请看过最新内容再试。"
                }
            }
        } catch {
            await session?.check(error, from: self)
            return MobileSession.message(error)
        }
        guard !ended else { return nil }
        if archived {
            forget(key)
            offline.remove(key)
            pages[key] = nil
        } else {
            trash.change { $0.filter { $0.id != id } }
        }
        return nil
    }

    /// An article got new words here.
    func changed(_ key: ShelfItem.Key, title: String, rev: Int) async {
        rename(key, title, rev)
        await pages[key]?.open()
        await refreshLists()
        // The lists of this phone show it too. The person who saves does not wait for the whole list.
        if let joint { Task { await joint.refreshGuests(anew: true) } }
    }
}

private extension ReadingProblem {
    var isConflict: Bool { if case .refused(409, _) = self { true } else { false } }
}
