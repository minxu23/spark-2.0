import CryptoKit
import Foundation
import SparkCore
import SparkMobile

extension Notification.Name {
    /// A device changed something in the library with this folder. An open window reads it again.
    static let personalWrote = Notification.Name("spark.personal.wrote")
    /// A device added to a research project of the library with this folder.
    static let personalResearch = Notification.Name("spark.personal.research")
}

/// Takes what was done on a phone or tablet into the library.
///
/// A file of the library is only changed when the result, read as the phone reads it, is exactly what the phone has.
/// Otherwise the file stays as it was, and the text of the phone is kept beside it.
extension PersonalCatalog {
    typealias Journal = @MainActor @Sendable () -> ReadingJournal

    private var arriving: URL { caches.appendingPathComponent("Arriving") }

    /// The present state of the files, because the last change may have been a moment ago.
    private func current() async throws -> LocalLibrary {
        try await refresh(always: checked == nil)
        guard let library else { throw Problem.unknown }
        return library
    }

    private func save(_ answer: PersonalLedger.Answer) throws {
        ledger?.keep(answer)
        try store.write(ledger, name)
    }

    private func wrote() {
        checked = nil
        let folder = location.folder
        Task { @MainActor in NotificationCenter.default.post(name: .personalWrote, object: folder) }
    }

    // MARK: Files

    /// The next part of a file. Gives how much of it is here, so that the device goes on from there.
    func put(_ digest: String, size: Int, offset: Int, _ data: Data) throws -> Int {
        guard digest.wholeMatch(of: /[0-9a-f]{64}/) != nil, (1...Int(MacShare.largestThere)).contains(size), offset >= 0, data.count <= MacShare.sent else { throw Problem.unknown }
        let manager = FileManager.default, place = arriving.appendingPathComponent(digest)
        try manager.createDirectory(at: arriving, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if !manager.fileExists(atPath: place.path) { guard manager.createFile(atPath: place.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { throw CocoaError(.fileWriteUnknown) } }
        let handle = try FileHandle(forUpdating: place)
        defer { try? handle.close() }
        let have = Int(try handle.seekToEnd())
        guard have == offset, have + data.count <= size, !data.isEmpty else { return have }
        try handle.write(contentsOf: data)
        if have + data.count == size {
            try handle.synchronize()
            guard try SparkTransport.fingerprint(Data(contentsOf: place, options: .mappedIfSafe)) == digest else {
                try handle.truncate(atOffset: 0)
                return 0
            }
        }
        return have + data.count
    }

    private func arrived(_ file: MacShare.Article.File) throws -> Data {
        guard file.digest.wholeMatch(of: /[0-9a-f]{64}/) != nil else { throw Problem.unknown }
        let data = try Data(contentsOf: arriving.appendingPathComponent(file.digest))
        guard data.count == file.size, SparkTransport.fingerprint(data) == file.digest else { throw Problem.unknown }
        return data
    }

    // MARK: Texts

    /// Trouble with one article is not trouble with the folder, which `current` has just read. The others go on.
    private struct Unwritten: Error {}

    func takeReading(_ change: MacShare.Change, journal: @MainActor @Sendable () throws -> ReadingJournal) async throws -> MacShare.Done {
        guard let reading = change.reading, reading.isValid, UUID(uuidString: change.request) != nil,
              !change.isTrash, change.files.isEmpty, change.body.isEmpty, change.title.isEmpty,
              !change.base.isEmpty else { throw Problem.unknown }
        try await refresh(always: true)
        if let outcome = ledger?.answer(to: change.request)?.outcome { return .init(outcome) }
        guard let place = places[change.id], let library,
              ledger?.rows[living[place].row].text == change.base else { return .init(.passed) }
        let article = library.articles[living[place].article]
        let accepted = try await MainActor.run {
            var snapshot = try journal()
            guard let id = snapshot.identity(of: article) else { throw Problem.unknown }
            return try snapshot.accept(reading, for: id)
        }
        if accepted {
            if let index = places[change.id].map({ living[$0].row }),
               ledger?.rows[index].text == change.base,
               (ledger?.rows[index].state.reading?.updated ?? 0) < reading.updated {
                ledger?.rows[index].state.reading = reading
                ledger?.rows[index].own = ""
            }
            wrote()
        }
        let outcome: MacShare.Outcome = accepted ? .written : .passed
        try save(.init(request: change.request, outcome: outcome))
        return .init(outcome)
    }

    func take(_ change: MacShare.Change) async throws -> MacShare.Done {
        guard change.reading == nil else { throw Problem.unknown }
        let library = try await current()
        do {
            // An episode that the Mac collected a moment ago is not to be added a second time.
            if places[change.id] == nil, !change.isTrash, ["播客", "会议"].contains(change.category) { try await refresh(always: true) }
            return try await take(change, in: self.library ?? library)
        } catch is LibraryIssue { throw Unwritten() }
    }

    private func take(_ change: MacShare.Change, in library: LocalLibrary) async throws -> MacShare.Done {
        // The names stand in files and lists of this Mac.
        guard change.id.wholeMatch(of: /[A-Za-z0-9-]{8,80}/) != nil, UUID(uuidString: change.request) != nil else { throw Problem.unknown }
        // They may have been sent again after an answer that was lost.
        func clear() { for file in change.files where file.digest.wholeMatch(of: /[0-9a-f]{64}/) != nil { try? FileManager.default.removeItem(at: arriving.appendingPathComponent(file.digest)) } }
        if let answer = ledger?.answer(to: change.request), let outcome = answer.outcome { clear(); return .init(outcome, same: answer.same, covers: answer.covers) }
        let outcome: MacShare.Outcome
        // A kind of file that the library does not take. Nothing is written, so that nothing seems to be here that is not.
        let isFit = change.files.allSatisfy { LibraryAsset.types[($0.name as NSString).pathExtension.lowercased()] != nil }
        var same: (id: String, covers: Bool)?
        if !isFit { outcome = .passed } else if change.isTrash { outcome = try trash(change) } else if let place = places[change.id], let row = ledger?.rows[living[place].row] {
            let article = library.articles[living[place].article]
            if row.text == change.base, try await isWritten(change, over: article, in: library) { outcome = .written } else {
                try add(change, to: library, isCopy: true)
                outcome = .copied
            }
        } else if places[change.id] == nil, !library.articles.contains(where: { $0.sparkID == change.request.lowercased() }),
                  let id = change.base.isEmpty ? known(change, in: library) : nil {
            same = (id, try join(change, into: id, in: library))
            var aliases = ledger?.aliases ?? [:]
            aliases[change.id] = id
            ledger?.aliases = aliases
            outcome = .passed
            wrote()
        } else {
            // New, or deleted here and changed or taken out of the trash there since.
            try add(change, to: library, isCopy: false)
            outcome = .written
        }
        if outcome != .asked { try save(.init(request: change.request, outcome: outcome, same: same?.id, covers: same?.covers)) } else { try store.write(ledger, name) }
        clear()
        if outcome == .written || outcome == .copied { wrote() }
        return .init(outcome, same: same?.id, covers: same?.covers)
    }

    /// The name of the article that this arrival is the same episode as.
    private func known(_ change: MacShare.Change, in library: LocalLibrary) -> String? {
        if let id = ledger?.aliases?[change.id], places[id] != nil { return id }
        guard let article = ArrivingEpisode.find(change, in: library) else { return nil }
        guard let one = living.first(where: { library.articles[$0.article].id == article.id }) else { return nil }
        // Files of the device are not carried into a file that is there. Where that one has nothing of the episode and
        // the device has, it is taken in as before, or neither would get it.
        let there = EpisodeContent.Held(change.body)
        if !change.files.isEmpty, there.summary || there.words, let text = article.originals.values.first, EpisodeContent(text) == .intro { return nil }
        return one.id
    }

    /// Puts what the device has and the file has not into the file, where that can be done without doubt: into one
    /// that has nothing of the episode yet. Gives whether the file now holds at least as much as the device.
    private func join(_ change: MacShare.Change, into id: String, in library: LocalLibrary) throws -> Bool {
        guard let place = places[id] else { return false }
        let article = library.articles[living[place].article]
        guard article.documents.count == 1, let path = article.documents.first?.path else { return false }
        let text = try LibraryWriter.latest(location, path: path)
        let here = EpisodeContent.Held(text), there = EpisodeContent.Held(change.body)
        // Files of the device are not carried over here, so its copy keeps them.
        guard change.files.isEmpty else { return false }
        if EpisodeContent(text) == .intro, there.summary || there.words, let more = ArrivingEpisode.sections(change.body) {
            try LibraryWriter.write(location, path: path, text: text + (text.hasSuffix("\n") ? "\n" : "\n\n") + more + "\n", expected: text)
            return true
        }
        return here.covers(there)
    }

    /// False when the change cannot be carried into the file without doubt.
    private func isWritten(_ change: MacShare.Change, over article: Article, in library: LocalLibrary) async throws -> Bool {
        if try await isPictureRemoval(change, over: article, in: library) { return true }
        guard article.documents.count == 1, let document = article.documents.first, let original = article.originals[document.path],
              change.title == MacShare.title(article.title), original.ranges(of: document.markdown).count == 1 else { return false }
        func phone(_ article: Article) async -> PhoneCopy.Article {
            var report = PhoneExport.Report(), left = [PhoneExport.Row.Left]()
            return await PhoneExport.article(article, in: library, limit: .max, &report, &left).illustrated(load: load).article
        }
        let before = await phone(article), old = PhoneCopy.clean(before.body), names = Set(before.files.map(\.name))
        // Another file has no place in the article here.
        guard change.files.allSatisfy({ names.contains($0.name) }) else { return false }
        guard let markdown = PersonalPatch.apply(from: old, to: change.body, in: document.markdown) else { return false }
        var changed = article
        changed.documents[0].markdown = markdown
        guard await PhoneCopy.clean(phone(changed).body) == change.body else { return false }
        do { try LibraryWriter.write(location, path: document.path, text: original.replacingOccurrences(of: document.markdown, with: markdown), expected: original) } catch is LibraryWriter.Conflict { return false }
        return true
    }

    /// Pictures that the person took out on the phone leave the texts here too, and their files go to the trash.
    /// False for any other change, and when it is not certain which pictures are meant.
    private func isPictureRemoval(_ change: MacShare.Change, over article: Article, in library: LocalLibrary) async throws -> Bool {
        guard change.title == MacShare.title(article.title),
              article.documents.contains(where: { !PictureRemoval.references(in: $0.markdown).isEmpty }),
              article.documents.allSatisfy({ article.originals[$0.path]?.ranges(of: $0.markdown).count == 1 }) else { return false }
        func phone(_ article: Article) async -> PhoneCopy.Article {
            var report = PhoneExport.Report(), left = [PhoneExport.Row.Left]()
            return await PhoneExport.article(article, in: library, limit: .max, &report, &left).illustrated(load: load).article
        }
        // Names of pictures fetched from the web are counted anew without the ones that are gone.
        func words(_ text: String) -> [String] {
            let all = PictureRemoval.references(in: text)
            var blank = text
            for one in all.reversed() { blank.replaceSubrange(one.range, with: "![]") }
            return blank.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        let before = await phone(article), old = PhoneCopy.clean(before.body)
        // A file that the phone has under another name, or with other contents, says that both do not speak of the same pictures.
        guard change.files.allSatisfy({ file in before.files.contains { $0.name == file.name && SparkTransport.fingerprint($0.data) == file.digest } }) else { return false }
        /// The pictures of a text by what they show, because pictures from the web are named by their number.
        func shows(_ text: String, _ article: PhoneCopy.Article) -> [String] {
            let digests = Dictionary(article.files.map { ($0.name, SparkTransport.fingerprint($0.data)) }, uniquingKeysWith: { first, _ in first })
            return PictureRemoval.references(in: text).map { one in
                ArticleBlock.attachment(one.target).flatMap { digests[$0] } ?? PictureRemoval.plain(one.target)
            }
        }
        let shown = PictureRemoval.references(in: old)
        var left = [String: Int]()
        for one in PictureRemoval.references(in: change.body) { left[one.target, default: 0] += 1 }
        var gone = Set<Int>()
        for (number, one) in shown.enumerated() {
            if left[one.target, default: 0] > 0 { left[one.target, default: 0] -= 1 } else { gone.insert(number) }
        }
        // Every picture that the phone still has is one that it had.
        guard !gone.isEmpty, left.values.allSatisfy({ $0 == 0 }),
              words(PictureRemoval.removing(at: gone, from: old)) == words(change.body) else { return false }
        let had = shows(old, before), wanted = shows(change.body, before)
        struct Place: Hashable { let document, number: Int }
        var all = [(place: Place, target: String, isThere: Bool)]()
        for (index, document) in article.documents.enumerated() {
            for (number, one) in PictureRemoval.references(in: document.markdown).enumerated() {
                let isThere = one.target.hasPrefix("http") || LibraryAsset.resolve(one.target, from: document.path).flatMap({ library.asset($0) }) != nil
                all.append((Place(document: index, number: number), one.target, isThere))
            }
        }
        func without(_ places: Set<Place>) -> Article {
            var changed = article
            for (index, document) in article.documents.enumerated() {
                let mine = Set(places.filter { $0.document == index }.map(\.number))
                if !mine.isEmpty { changed.documents[index].markdown = PictureRemoval.removing(at: mine, from: document.markdown) }
            }
            return changed
        }
        /// Whether the phone would get exactly what it has now.
        func gives(_ places: Set<Place>) async -> Bool {
            let copy = await phone(without(places)), text = PhoneCopy.clean(copy.body)
            return words(text) == words(change.body) && shows(text, copy) == wanted
        }
        // The pictures here in the same order. One without a file is not on the phone.
        let here = all.filter { $0.isThere }
        var places: Set<Place>?
        if here.count == shown.count {
            let same = Set(gone.map { here[$0].place })
            if await gives(same) { places = same }
        }
        // The phone may have fewer: marks that count visitors and repeated pictures do not go there.
        // Then each picture here is taken out on trial, to learn which one of the phone it is.
        if places == nil, all.count <= 40 {
            let dropped = Set(gone.map { had[$0] })
            var found = Set<Place>()
            for one in all {
                let copy = await phone(without([one.place]))
                var rest = had
                for item in shows(PhoneCopy.clean(copy.body), copy) { if let index = rest.firstIndex(of: item) { rest.remove(at: index) } }
                guard rest.count == 1, dropped.contains(rest[0]) else { continue }
                found.insert(one.place)
            }
            // The same picture twice in a row stands there once.
            let targets = Set(all.filter { found.contains($0.place) }.map { $0.target })
            found.formUnion(all.filter { targets.contains($0.target) }.map { $0.place })
            if !found.isEmpty, await gives(found) { places = found }
        }
        guard let places else { return false }
        let changed = without(places)
        let targets = all.filter { places.contains($0.place) }.map { (path: article.documents[$0.place.document].path, target: $0.target) }
        for (index, document) in article.documents.enumerated() where changed.documents[index].markdown != document.markdown {
            guard let original = article.originals[document.path] else { return false }
            do {
                try LibraryWriter.write(location, path: document.path,
                                        text: original.replacingOccurrences(of: document.markdown, with: changed.documents[index].markdown), expected: original)
            } catch is LibraryWriter.Conflict { return false }
        }
        for one in targets {
            ArticlePictureTrash.record(one.target, path: one.path, location: location)
            if let file = ArticlePictureTrash.unused(one.target, path: one.path, location: location) { try? discard(file) }
        }
        return true
    }

    /// A file of its own.
    private func add(_ change: MacShare.Change, to library: LocalLibrary, isCopy: Bool) throws {
        // The number of the request is that of the file, so a sudden end between the file and the record makes no second one.
        let number = change.request.lowercased()
        func note(_ path: String) {
            guard !isCopy else { return }
            // The article keeps the name that it has on the device.
            let old = ledger?.rows.firstIndex { $0.id == change.id }
            let row = PersonalLedger.Row(id: change.id, key: old.flatMap { ledger?.rows[$0].key } ?? "phone:" + change.id, sparkID: number, documents: [.init(path: path, digest: "", inode: 0)])
            if let old { ledger?.rows[old] = row } else { ledger?.rows.append(row) }
            ledger?.rows.removeAll { $0.sparkID == number && $0.id != change.id }
        }
        if let there = library.articles.first(where: { $0.sparkID == number }), let path = there.documents.first?.path { return note(path) }
        let plain = change.title.split(whereSeparator: \.isNewline).joined(separator: " "), title = isCopy ? plain + "（手机上的改动）" : plain
        let kind = Article.categories.dropFirst().contains(change.category) ? change.category : "随手记", date = Date(timeIntervalSince1970: Double(change.created ?? Int(now().timeIntervalSince1970)))
        // What was clipped is named by the day it was published, what was written by the day it was made.
        let named = ["剪藏", "论文"].contains(kind)
            ? (change.published ?? ArticleFacts(in: change.body).published).map { Date(timeIntervalSince1970: Double($0)) } ?? date : date
        let destination = LibraryWriter.archiveDestination(library, kind: kind, title: title, source: change.source, reportType: "", date: named)
        // The Mac says these lines by itself, from the head of the file.
        let facts = ArticleFacts(in: change.body)
        var body = change.link == nil && change.body.contains("原网页：") ? change.body : ArticleFacts.bare(change.body)
        let folder = (destination.path as NSString).deletingLastPathComponent
        var pdf: String?
        for file in change.files {
            let asset = OfflineCapture.Asset(data: try arrived(file), ext: (file.name as NSString).pathExtension.lowercased())
            // The path names a note beside the file, which is what decides the folder. The file is named by what it holds.
            try OfflineCapture.store(asset, at: folder + "/attachments/attachment.md", library: library)
            for name in [file.name, file.name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? file.name] {
                body = body.replacing("](attachments/\(name))", with: "](attachments/\(asset.name))").replacing("](<attachments/\(name)>)", with: "](attachments/\(asset.name))")
                    .replacing("](<\(name)>)", with: "](attachments/\(asset.name))").replacing("](\(name))", with: "](attachments/\(asset.name))")
                    // A phone embeds what it took in as a file by the name alone.
                    .replacing("![[\(name)]]", with: "![](attachments/\(asset.name))")
            }
            if asset.ext == "pdf", pdf == nil { pdf = "attachments/" + asset.name }
        }
        let published = (change.published ?? facts.published).map { Date(timeIntervalSince1970: Double($0)).formatted(.iso8601) } ?? ""
        var text = LibraryWriter.document(title, kind: kind, source: change.source.isEmpty ? "手机" : change.source, body: body, link: change.link ?? "", published: published)
        var head = [String]()
        if let pdf { head.append("pdf: " + pdf) }
        if let author = change.author ?? facts.author { head.append("author: " + Self.value(author)) }
        if let summary = change.summary, !summary.isEmpty { head.append("tldr: " + Self.value(summary)) }
        // So that the same sound is known when another device brings it.
        if let audio = change.audio, !audio.isEmpty { head.append("audio_url: " + Self.value(audio)) }
        if let seconds = change.seconds ?? facts.seconds, seconds > 0 { head.append("duration: \(seconds)") }
        text = "---\n" + head.map { $0 + "\n" }.joined() + text.dropFirst(4)
        // The library reads a head without taking signs in front of quotation marks away.
        if title.contains("\""), let line = text.split(separator: "\n").first(where: { $0.hasPrefix("title: ") }) { text.replaceSubrange(line.startIndex..<line.endIndex, with: "title: " + Self.value(title)) }
        try note(destination.create(MarkdownIdentity(text).setting(number)))
    }

    /// One line in the head of a file, as this library and others read it.
    private static func value(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ").replacing("\\", with: "＼")
        if !line.contains("\"") { return "\"" + line + "\"" }
        return line.contains("'") ? "\"" + line.replacing("\"", with: "”") + "\"" : "'" + line + "'"
    }

    private func trash(_ change: MacShare.Change) throws -> MacShare.Outcome {
        guard let place = places[change.id], let row = ledger?.rows[living[place].row], row.text == change.base else { return .passed }
        guard ledger?.mayTrash(of: living.count, now: Int(now().timeIntervalSince1970)) == true else { return .asked }
        // Into the trash of the Mac, where every file can be put back.
        for document in row.documents { try discard(location.folder.appendingPathComponent(document.path)) }
        ledger?.rows[living[place].row].isGone = true
        return .written
    }

    /// The person said on the Mac that so many may go.
    func allowTrash() throws {
        ledger?.asked = nil
        ledger?.allowed = Int(now().timeIntervalSince1970) + 3600
        try store.write(ledger, name)
    }

    // MARK: Marks, notes and choices

    func take(_ note: MacShare.Note, journal: Journal) async throws -> MacShare.Noted {
        let library = try await current()
        do { return try await take(note, in: library, journal: journal) } catch is LibraryIssue { throw Unwritten() }
    }

    private func take(_ note: MacShare.Note, in library: LocalLibrary, journal: Journal) async throws -> MacShare.Noted {
        let begun = ledger?.answer(to: note.request)
        if let missed = begun?.missed { return .init(missed: missed) }
        guard let place = places[note.id] ?? ledger?.aliases?[note.id].flatMap({ places[$0] }) else { throw Problem.unknown }
        let article = library.articles[living[place].article]
        var missed = [String]()

        // First what stands in the file itself.
        if let document = article.documents.first, let original = article.originals[document.path], begun?.wrote != LibraryWriter.hash(original) {
            var text = original
            func edit(_ name: String, _ make: (String) -> String?) { if let new = make(text) { text = new } else { missed.append(name) } }
            let isOne = article.documents.count == 1
            if !note.tagged.isEmpty || !note.untagged.isEmpty { edit("tags") { PersonalEdit.tags($0, adding: note.tagged, removing: note.untagged) } }
            if let words = note.reflection { edit("reflection") { PersonalEdit.reflection($0, from: words.old, to: words.new) } }
            for (key, words) in note.notes.sorted(by: { $0.key < $1.key }) where key.hasPrefix(MacShare.State.inline) { edit(key) { isOne ? PersonalEdit.mark($0, key: key, note: words.new) : nil } }
            // From the last one on, because the marks behind one that goes get other keys.
            for key in note.removed.sorted(by: { $0.compare($1, options: .numeric) == .orderedDescending }) where key.hasPrefix(MacShare.State.inline) { edit(key) { isOne ? PersonalEdit.mark($0, key: key, note: nil) : nil } }
            if text != original {
                try save(.init(request: note.request, wrote: LibraryWriter.hash(LibraryWriter.stored(text, replacing: original))))
                try LibraryWriter.write(location, path: document.path, text: text, expected: original)
            }
        }

        let texts = article.documents.map { document in
            (path: document.path, text: MarkedText(PhoneCopy.clean(PhoneText(document.markdown, title: article.title, link: nil) { _ in nil }.body), title: article.title))
        }
        // A highlight of a copy that the phone is about to give up has to stand in the text here. If it does not, the copy stays.
        let isHanded = places[note.id] == nil
        // The open window owns the reading state, so it is written where that lives.
        missed += try await MainActor.run {
            var journal = journal(), missed = [String]()
            guard let id = journal.identity(of: article) else { throw Problem.unknown }
            if let starred = note.starred { journal.setFlag("star", id, value: starred) }
            if let later = note.later { journal.setFlag("later", id, value: later) }
            for mark in note.added {
                guard let path = (texts.first { $0.text.find(mark.quote, before: mark.before, after: mark.after) != nil } ?? (texts.count == 1 && !isHanded ? texts.first : nil))?.path else { missed.append(mark.key); continue }
                try journal.save(.init(id: String(mark.key.dropFirst(MacShare.State.own.count)), block: ReadingJournal.anywhere, start: 0, quote: mark.quote, comment: mark.note, total: 1, before: mark.before, after: mark.after), path: path)
            }
            for (key, words) in note.notes where key.hasPrefix(MacShare.State.own) {
                let id = String(key.dropFirst(MacShare.State.own.count))
                guard let (path, old) = article.documents.lazy.compactMap({ document in journal.marks(document.path).first { $0.id == id }.map { (document.path, $0) } }).first else { missed.append(key); continue }
                var new = old
                new.comment = words.new
                try journal.save(new, path: path)
            }
            for key in note.removed where key.hasPrefix(MacShare.State.own) {
                for document in article.documents { try journal.remove(String(key.dropFirst(MacShare.State.own.count)), path: document.path) }
            }
            return missed
        }
        try save(.init(request: note.request, missed: missed))
        wrote()
        return .init(missed: missed)
    }
}
