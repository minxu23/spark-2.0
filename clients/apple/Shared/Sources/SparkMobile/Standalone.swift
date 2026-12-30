import Foundation
import SparkCore

/// The phone without any service: its own library, and the way between it and a service.
extension MobileSession {
    /// Whether this phone can keep a library at all.
    public var hasLibrary: Bool { library != nil }

    /// What the screens show: the library of this phone or the connected service.
    public var current: Connection? { showsLocal ? local : connection }

    /// Makes the library ready without showing it.
    func openLibrary() {
        guard let library else { return }
        if local == nil {
            // As the connection names it.
            let identity = ReadingStore.Identity(service: "local", workspace: LocalLibrary.info.workspace, member: LocalLibrary.info.member)
            let store = ReadingStore(folder: library.notes, identity: identity)
            store.standsAlone = true
            let send = library.send(there: { [weak self] in self?.local?.guests?.snapshot }) { [weak store] in store?.states ?? [:] }
            let clipper = Clipper(library: library, read: readPage, load: loadFeed)
            let new = Connection(client: ReadingClient(route: LocalLibrary.route, token: "local", isLibrary: true, files: { try await library.files(of: $0, revision: $1) }, send: send), token: "local", info: LocalLibrary.info,
                                 service: .team, expires: .max, notes: library.notes, earlier: store, clipper: clipper, send: send)
            new.session = self
            clipper.connection = new
            local = new
            Task(priority: .utility) {
                try? await library.takePlaces()
                try? await library.mendSummaries()
                await new.refreshLists()
            }
        }
    }

    public func showLibrary() {
        guard let library else { return }
        openLibrary()
        showsLocal = true
        library.wasOpen = true
        Task {
            await local?.clipper?.run()
            await subscriptions?.checkIfDue()
            episodes?.resume()
        }
    }

    /// Or the welcome page, where a service can be connected.
    public func showService() {
        guard showsLocal else { return }
        local?.store.flush()
        episodes?.study?.pause()
        showsLocal = false
        library?.wasOpen = false
    }

    /// Nil while the phone is locked.
    public func librarySize() async -> (count: Int, bytes: Int)? {
        guard let library else { return nil }
        return try? await library.size()
    }

    /// The title of the article in the library that came from the same page.
    public func collected(_ address: String?) async -> String? {
        guard let address, let library else { return nil }
        return try? await library.title(from: address)
    }

    public func savedArticle(_ address: String) async -> ShelfItem? {
        guard let library, showsLocal, let selection = current?.id,
              let row = try? await library.savedArticle(address),
              current?.id == selection, !Task.isCancelled else { return nil }
        return ShelfItem(kind: .doc, id: row.id, title: row.title, rev: row.rev, updated: row.updated)
    }

    /// Puts one collected item into the library. It leaves 「待提交」 only once it is there.
    @discardableResult public func collect(_ id: UUID, from inbox: Inbox) async -> Bool {
        await collectWithReceipt(id, from: inbox) != nil
    }

    /// A duplicate may resolve to a different item than the incoming UUID.
    public func collectWithReceipt(_ id: UUID, from inbox: Inbox) async -> String? {
        guard let library, let folder = inbox.folder, let item = inbox.items.first(where: { $0.id == id }), item.submission == nil else { return nil }
        // Another window, or the round over all of them, is at it already.
        guard inbox.collecting.insert(id).inserted else { return nil }
        defer { inbox.collecting.remove(id) }
        var files = [Data]()
        for file in item.files {
            guard let data = folder.data(file, of: id) else {
                inbox.report("「\(file.name)」读不出来，没有存进本机资料库，仍在「待提交」里。")
                return nil
            }
            files.append(data)
        }
        let new: String
        do {
            new = try await library.collect(item, files: files)
            // Keep page imports offline. The reader offers an explicit download for missing pictures.
            if item.later == true {
                openLibrary()
                local?.set(.later, true, of: ShelfItem(kind: .doc, id: new, title: item.title, rev: 1, updated: Int(item.created.timeIntervalSince1970)))
            }
        } catch {
            inbox.report(Self.message(error))
            return nil
        }
        await local?.refreshLists()
        guard inbox.items.first(where: { $0.id == id }) == item else {
            // Written on while it was stored. The library has the earlier words, and these stay.
            inbox.report("存进本机资料库后你又改了内容，改过的这一份仍在「待提交」里。")
            return nil
        }
        inbox.remove(id)
        if let local, showsLocal { Task { await local.clipper?.run() } }
        return new
    }

    /// What was shared from other apps while no service was there to choose. What waits for a service stays, also after that one is gone.
    public func collectAll(from inbox: Inbox) async {
        inbox.folder?.goesToLibrary = showsLocal && isAlone
        guard showsLocal, isAlone else { return }
        for item in inbox.items.reversed() where item.goesToLibrary == true && item.place == .waiting && item.submission == nil {
            guard showsLocal, isAlone, !Task.isCancelled else { return }
            // One that cannot be read must not keep the others waiting.
            await collect(item.id, from: inbox)
        }
    }
}

extension Connection {
    /// The library of this phone, as opposed to a service.
    public var isLocal: Bool { clipper != nil }

    /// Takes an article out of the trash of this phone for good.
    public func deleteForever(_ id: String) async -> String? {
        guard isLocal, let library = session?.library else { return "这里不能彻底删除。" }
        do {
            guard try await library.delete(id) else {
                await trash.load()
                return "这篇已经不在废纸篓里，没有删除。"
            }
        } catch { return MobileSession.message(error) }
        store.change(.init(kind: .doc, id: id)) { $0 = ReadingRecord() }
        drafts.remove(id)
        trash.change { $0.filter { $0.id != id } }
        return nil
    }
}

extension ReaderPage {
    /// Reads the web page of this article, when it lies in the library of this phone.
    public var clipper: Clipper? { connection?.clipper }

    /// Writes a summary of this article, when it lies in the library of this phone.
    public var episodes: Episodes? { connection?.isLocal == true && item.kind == .doc ? connection?.session?.episodes : nil }
}

extension ReadingStore {
    /// The choices and notes of the person, by article, for the lists of the library.
    var states: [String: LocalLibrary.State] {
        all.reduce(into: [:]) { result, item in
            guard item.key.kind == .doc else { return }
            result[item.key.id] = item.value.state
        }
    }
}
