import Foundation
import SparkCore

/// What was collected, changed, marked or thrown away here goes to the person's own Mac.
///
/// Only what both sides once had in common can be changed or thrown away there. An article that was in the trash
/// before the first meeting is never named to the Mac.
extension MacSync {
    /// True when the Mac has something new, so that its list is worth another look.
    func upload(_ client: MacClient, supportsReading: Bool) async throws -> Bool {
        guard let store = session?.local?.store else { return false }
        var sent = false, away = [Kept]()
        let states = store.states
        isAsked = false
        // What a service has already must not go to the Mac as well.
        let atServices = await library.heldByServices()
        for entry in try await library.all() {
            try Task.checkCancellation()
            // It goes with a later round.
            if await library.isHeldBack(entry.id) { continue }
            do {
                // A report that a model here made of the Mac's articles is the Mac's too, and has yet to get there.
                // A copy of an episode that the Mac had already. Its marks are still on the way there.
                if let hand = contents.handing?[entry.id] {
                    try await self.hand(entry, over: hand, store, client)
                    sent = true
                    continue
                }
                if contents.merged?[entry.id] == entry.rev, !entry.archived { away.append(.init(id: entry.id, title: entry.title, files: [])) }
                if entry.origin == nil || entry.origin == PhoneCopy.origin && entry.sources != nil && contents.pairs[entry.id] == nil {
                    guard isWanted(entry, states[entry.id]), session?.librarySync?.holds(entry.id) != true, atServices?.held.contains(entry.id) != true else { continue }
                    // It may have reached a service or not, or nobody can say. It waits, and the person sees that it does.
                    guard let atServices, !atServices.sending.contains(entry.id) else { away.append(.init(id: entry.id, title: entry.title, files: [])); continue }
                    if try await create(entry, client) { sent = true } else if contents.refused?[entry.id] == entry.rev { away.append(.init(id: entry.id, title: entry.title, files: [])) }
                    continue
                }
                guard entry.origin == PhoneCopy.origin, let pair = contents.pairs[entry.id] else { continue }
                if entry.archived {
                    if pair.isBuried != true, pair.isTrashed != true, !pair.text.isEmpty, try await trash(entry, pair, client) { sent = true }
                    continue
                }
                if pair.isTrashed == true || pair.isBuried == true {
                    // Taken out of the trash again here. The Mac gets it anew.
                    contents.pairs[entry.id]?.isTrashed = nil
                    contents.pairs[entry.id]?.isBuried = nil
                    contents.pairs[entry.id]?.text = ""
                    contents.pairs[entry.id]?.content = nil
                    // Nothing else tells that it is to be sent.
                    contents.pairs[entry.id]?.rev = 0
                    // What the Mac gets is new to it, so every mark and choice here is sent again, and none counts as taken away there.
                    contents.pairs[entry.id]?.base = MacShare.State()
                    contents.pairs[entry.id]?.marks = [:]
                    contents.pairs[entry.id]?.state = ""
                    contents.pairs[entry.id]?.absent = nil
                    contents.pairs[entry.id]?.missed = nil
                }
                if try await change(entry, client) { sent = true }
                if try await note(entry, store, client) { sent = true }
                if supportsReading, try await sendReading(entry, store, client) { sent = true }
                if contents.pairs[entry.id]?.refused != nil || contents.pairs[entry.id]?.missed != nil { away.append(.init(id: entry.id, title: entry.title, files: [])) }
            } catch ReadingProblem.refused(503, "preparing") {
                // The Mac looks through its library again. The rest goes with the next round.
                break
            } catch ReadingProblem.refused(409, _) {
                // The Mac changed it at this moment. The next round knows more.
            } catch ReadingProblem.refused(404, _) {} catch let ReadingProblem.refused(status, _) where [400, 413, 500].contains(status) {
                // The trouble lies in this one article, and the others go on.
                away.append(.init(id: entry.id, title: entry.title, files: []))
            } catch LocalLibrary.Problem.missing { away.append(.init(id: entry.id, title: entry.title, files: [])) }
        }
        unsent = away
        try save()
        return sent
    }

    /// Everything that the person collected or worked on. What a subscription brought and nobody touched stays here.
    private func isWanted(_ entry: LocalLibrary.Entry, _ state: LocalLibrary.State?) -> Bool {
        guard !entry.archived, contents.refused?[entry.id] != entry.rev else { return false }
        if case .waiting = entry.page { return false }
        return Self.isTouched(entry, state)
    }

    static func isTouched(_ entry: LocalLibrary.Entry, _ state: LocalLibrary.State?) -> Bool {
        entry.feed == nil || entry.writer != nil || !entry.request.isEmpty || state.map { $0.starred || $0.later || $0.notes > 0 || !$0.tags.isEmpty } == true
    }

    // MARK: Texts

    private func create(_ entry: LocalLibrary.Entry, _ client: MacClient) async throws -> Bool {
        guard let whole = try await library.whole(entry.id) else { return false }
        let known = contents.requests?[entry.id], digest = whole.digest + whole.fileDigest
        let request = known?.digest == digest ? known! : Request(id: UUID().uuidString, digest: digest)
        contents.requests = (contents.requests ?? [:]).merging([entry.id: request]) { $1 }
        let done = try await send(entry, whole, base: "", request: request.id, client)
        contents.requests?[entry.id] = nil
        // The Mac has this episode already. Nothing is added there, and nothing is sent again unless the text changes here.
        if let same = done.same {
            contents.refused = (contents.refused ?? [:]).merging([entry.id: entry.rev]) { $1 }
            // As collected, or with what a model wrote into it then: nothing that only this copy has.
            // A word written beside a shared link stands before it, and stays there when a model writes the summary.
            // The article of the Mac has none of it.
            // A clipped page names the link first, so there anything beside the link counts.
            let annotated = entry.feed == nil && entry.link.map { link in
                let parts = whole.body.components(separatedBy: "原网页：" + link)
                func holds(_ text: String) -> Bool { !text.replacingOccurrences(of: LocalLibrary.placeholder, with: "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                return parts.count > 1 && (holds(parts[0]) || (entry.rev == 1 || entry.visibleKind != nil) && holds(parts.dropFirst().joined()))
            } == true
            if done.covers == true, !annotated, entry.rev == 1 || entry.rev == 2 && entry.writer != nil {
                contents.handing = (contents.handing ?? [:]).merging([entry.id: same]) { $1 }
            } else {
                contents.merged = (contents.merged ?? [:]).merging([entry.id: entry.rev]) { $1 }
            }
            try save()
            if let hand = contents.handing?[entry.id], let store = session?.local?.store { try await self.hand(entry, over: hand, store, client) }
            return true
        }
        guard done.outcome != .passed else {
            contents.refused = (contents.refused ?? [:]).merging([entry.id: entry.rev]) { $1 }
            return false
        }
        guard try await library.claim(entry.id) else { return false }
        // Its marks and notes follow once the Mac has given it back.
        contents.pairs[entry.id] = Pair(text: "", rev: entry.rev, base: MacShare.State())
        try save()
        return true
    }

    private func change(_ entry: LocalLibrary.Entry, _ client: MacClient) async throws -> Bool {
        guard var pair = contents.pairs[entry.id], entry.rev != pair.rev || pair.isHeld == true, let whole = try await library.whole(entry.id) else { return false }
        if pair.content == whole.digest + whole.fileDigest {
            // Only its place on the shelf changed. If the Mac has a newer text, nothing stands in its way.
            contents.pairs[entry.id]?.rev = entry.rev
            contents.pairs[entry.id]?.isHeld = nil
            return pair.isHeld == true
        }
        // Its text came to be before both sides met, and nobody knows from which one.
        guard !pair.text.isEmpty || pair.content == nil else { return false }
        let digest = whole.digest + whole.fileDigest
        guard pair.refused != digest else { return false }
        let request = pair.request?.digest == digest ? pair.request! : Request(id: UUID().uuidString, digest: digest)
        contents.pairs[entry.id]?.request = request
        let done = try await send(entry, whole, base: pair.isHeld == true ? "" : pair.text, request: request.id, client)
        let outcome = done.outcome
        pair = contents.pairs[entry.id] ?? pair
        pair.request = nil
        if outcome == .passed { pair.refused = digest } else {
            // The Mac has these words now, in the article or beside it. Its article takes the place of this one.
            (pair.text, pair.rev, pair.isHeld, pair.refused, pair.content) = ("", entry.rev, nil, nil, nil)
        }
        contents.pairs[entry.id] = pair
        try save()
        return outcome != .passed
    }

    private func trash(_ entry: LocalLibrary.Entry, _ pair: Pair, _ client: MacClient) async throws -> Bool {
        let request = pair.request?.digest == "trash" ? pair.request! : Request(id: UUID().uuidString, digest: "trash")
        contents.pairs[entry.id]?.request = request
        var change = MacShare.Change(id: entry.id, request: request.id, base: pair.text)
        change.isTrash = true
        let done: MacShare.Done = try await client.call(MacShare.Operation.change.rawValue, Self.payload(change))
        guard done.outcome != .asked else { isAsked = true; return false }
        contents.pairs[entry.id]?.isTrashed = true
        contents.pairs[entry.id]?.request = nil
        try save()
        return done.outcome == .written
    }

    private func send(_ entry: LocalLibrary.Entry, _ whole: LocalLibrary.Whole, base: String, request: String, _ client: MacClient) async throws -> MacShare.Done {
        var change = MacShare.Change(id: entry.id, request: request, base: base)
        (change.title, change.body, change.category, change.source) = (whole.title, whole.body, entry.category, entry.source)
        (change.link, change.author, change.published, change.created) = (entry.link, entry.author, entry.published, entry.created)
        (change.summary, change.seconds) = (entry.summary, entry.seconds)
        (change.video, change.audio) = (entry.video, entry.audio)
        change.files = whole.files.map { .init(name: $0.name, digest: SparkTransport.fingerprint($0.data), size: $0.data.count) }
        // Written down first, so that the same request goes out again after a sudden end.
        try save()
        for (file, data) in zip(change.files, whole.files) where !data.data.isEmpty { try await put(file, data.data, client) }
        change.files.removeAll { $0.size == 0 }
        let done: MacShare.Done = try await client.call(MacShare.Operation.change.rawValue, Self.payload(change))
        return done
    }

    /// The marks and choices of this copy go to the article of the Mac under the name of the copy, which the Mac
    /// knows. They come back with that article. Only when all of them found their place does the copy go to the trash.
    /// What a lost connection interrupts is taken up with the next round.
    private func hand(_ entry: LocalLibrary.Entry, over same: String, _ store: ReadingStore, _ client: MacClient) async throws {
        func end(isKept: Bool) throws {
            contents.handing?[entry.id] = nil
            if isKept { contents.merged = (contents.merged ?? [:]).merging([entry.id: entry.rev]) { $1 } }
            try save()
        }
        // Left over from a round that ended suddenly.
        contents.pairs[entry.id] = nil
        guard !entry.archived, store.change(.init(kind: .doc, id: entry.id), tells: false, { _ in }),
              // Thrown away here: the copy stays, and the other one does not come back by itself.
              try await library.deleted(same) == nil, try await library.entry(same)?.archived != true,
              // Words that were heard here, or work that the person waits for.
              entry.hasWords != true, session?.episodes?.job(entry.id)?.isOpen != true else { return try end(isKept: !entry.archived) }
        let was = store.record(.init(kind: .doc, id: entry.id))
        // Nothing but what is here is new to the Mac.
        contents.pairs[entry.id] = Pair(text: entry.id, rev: entry.rev, base: MacShare.State())
        defer { contents.pairs[entry.id] = nil }
        // Gone from the Mac since it named it: the copy stays here, and is not asked about for ever.
        do { _ = try await note(entry, store, client) } catch ReadingProblem.refused(404, _) { return try end(isKept: true) }
        let pair = contents.pairs.removeValue(forKey: entry.id)
        // A highlight that has no place in the text there stays with its copy.
        guard let pair, pair.missed == nil, pair.marks.count == was.highlights.count,
              try await library.entry(entry.id)?.rev == entry.rev,
              store.record(.init(kind: .doc, id: entry.id)) == was else { return try end(isKept: true) }
        try await library.setArchived(entry.id, true)
        if was.read != nil || was.moved != nil || was.stayed != nil {
            store.change(.init(kind: .doc, id: same), tells: false) {
                ($0.read, $0.moved, $0.stayed) = (was.read, was.moved, was.stayed)
            }
        }
        try end(isKept: false)
    }

    private func put(_ file: MacShare.Article.File, _ data: Data, _ client: MacClient) async throws {
        struct Answer: Decodable, Sendable { let size: Int }
        var offset = 0, resets = 0
        while offset < data.count {
            let part = data[(data.startIndex + offset)..<(data.startIndex + min(offset + MacShare.sent, data.count))]
            let answer: Answer = try await client.call(MacShare.Operation.put.rawValue, ["digest": file.digest, "size": file.size, "offset": offset, "data": part.base64EncodedString()])
            if answer.size <= offset { resets += 1 }
            guard resets < 3, (0...data.count).contains(answer.size) else { throw ReadingProblem.unreadable }
            offset = answer.size
        }
    }

    static func payload(_ value: some Encodable) throws -> [String: any Sendable] {
        func plain(_ value: Any) -> any Sendable {
            switch value {
            case let words as String: words
            case let list as [Any]: list.map(plain)
            case let fields as [String: Any]: fields.mapValues(plain)
            case let number as NSNumber where CFGetTypeID(number) == CFBooleanGetTypeID(): number.boolValue
            case let number as NSNumber: number.intValue
            default: NSNull()
            }
        }
        let fields = try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any] ?? [:]
        return fields.mapValues(plain)
    }

    // MARK: Marks, notes and choices

    private func sendReading(_ entry: LocalLibrary.Entry, _ store: ReadingStore, _ client: MacClient) async throws -> Bool {
        guard let pair = contents.pairs[entry.id], !pair.text.isEmpty, pair.rev == entry.rev,
              pair.isHeld != true, let base = pair.base, pair.state != "?",
              let reading = store.record(.init(kind: .doc, id: entry.id)).readingForMac,
              reading.updated > (base.reading?.updated ?? 0) else { return false }
        let value: [String: any Sendable] = ["fraction": reading.fraction, "updated": reading.updated]
        let digest = "reading:\(pair.text):\(reading.updated):\(reading.fraction)"
        let request = pair.readingRequest?.digest == digest ? pair.readingRequest! : Request(id: UUID().uuidString, digest: digest)
        contents.pairs[entry.id]?.readingRequest = request
        try save()
        let done: MacShare.Done = try await client.call(MacShare.Operation.change.rawValue,
            ["id": entry.id, "base": pair.text, "request": request.id, "reading": value])
        contents.pairs[entry.id]?.readingRequest = nil
        if done.outcome == .written {
            store.change(.init(kind: .doc, id: entry.id), shows: false, tells: false) {
                if $0.personalReading == reading { $0.pendingReading = nil }
            }
        }
        return done.outcome == .written
    }

    private func note(_ entry: LocalLibrary.Entry, _ store: ReadingStore, _ client: MacClient) async throws -> Bool {
        // Without a common beginning everything here would look new, and everything missing would look taken away.
        guard let pair = contents.pairs[entry.id], let base = pair.base, !pair.text.isEmpty, pair.state != "?" else { return false }
        let record = store.record(.init(kind: .doc, id: entry.id))
        var note = MacShare.Note(id: entry.id, request: ""), here = [UUID: Highlight]()
        for mark in record.highlights { here[mark.id] = mark }
        for mark in base.marks {
            guard let id = pair.marks[mark.key] else { continue }
            if let own = here[id] { if own.note != mark.note { note.notes[mark.key] = .init(old: mark.note, new: own.note) } } else if pair.absent?.contains(mark.key) != true { note.removed.append(mark.key) }
        }
        let known = Set(pair.marks.values), new = record.highlights.filter { $0.section == .body && !known.contains($0.id) && $0.quote?.isEmpty == false }
        if !new.isEmpty {
            let body = try await library.text(entry)
            note.added = await Self.surroundings(new, in: body, title: entry.title)
        }
        // What was missing from the first moment on stays on the Mac.
        func isAbsent(_ name: String) -> Bool { pair.absent?.contains(name) == true }
        if record.reflection != base.reflection, !(record.reflection.isEmpty && isAbsent("reflection")) { note.reflection = .init(old: base.reflection, new: record.reflection) }
        (note.tagged, note.untagged) = (record.tags.filter { !base.tags.contains($0) }, base.tags.filter { !record.tags.contains($0) && !isAbsent("tag:" + $0) })
        let (starred, later) = (record.starred?.value ?? false, record.later?.value ?? false)
        if starred != base.starred { note.starred = starred }
        if later != base.later { note.later = later }
        guard !note.isEmpty else {
            if pair.missed != nil { contents.pairs[entry.id]?.missed = nil }
            return false
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let digest = try SparkTransport.fingerprint(encoder.encode(note))
        // The same thing found no place before.
        guard pair.missed?.first != digest else { return false }
        let request = pair.request?.digest == digest ? pair.request! : Request(id: UUID().uuidString, digest: digest)
        contents.pairs[entry.id]?.request = request
        try save()
        note.request = request.id
        let answer: MacShare.Noted = try await client.call(MacShare.Operation.note.rawValue, Self.payload(note))
        let missed = Set(answer.missed)
        guard var now = contents.pairs[entry.id], var agreed = now.base else { return false }
        for mark in note.added where !missed.contains(mark.key) {
            agreed.marks.append(.init(key: mark.key, quote: mark.quote, nth: 0, count: 0, note: mark.note))
            now.marks[mark.key] = mark.id
        }
        for (key, words) in note.notes where !missed.contains(key) { if let index = agreed.marks.firstIndex(where: { $0.key == key }) { agreed.marks[index].note = words.new } }
        for key in note.removed where !missed.contains(key) {
            agreed.marks.removeAll { $0.key == key }
            now.marks[key] = nil
        }
        if let words = note.reflection, !missed.contains("reflection") { agreed.reflection = words.new }
        if !missed.contains("tags") { agreed.tags = record.tags + base.tags.filter { !record.tags.contains($0) && isAbsent("tag:" + $0) } }
        if let starred = note.starred { agreed.starred = starred }
        if let later = note.later { agreed.later = later }
        (now.base, now.request, now.missed) = (agreed, nil, nil)
        contents.pairs[entry.id] = now
        if !missed.isEmpty {
            // Asked once more only when something else changed. What is left of it is known by its digest then.
            contents.pairs[entry.id]?.missed = [try SparkTransport.fingerprint(encoder.encode(left(of: note, missed)))]
        }
        try save()
        return true
    }

    /// What of a note is still to be sent, as the next round makes it.
    private func left(of note: MacShare.Note, _ missed: Set<String>) -> MacShare.Note {
        var left = MacShare.Note(id: note.id, request: "")
        (left.added, left.notes, left.removed) = (note.added.filter { missed.contains($0.key) }, note.notes.filter { missed.contains($0.key) }, note.removed.filter(missed.contains))
        if missed.contains("reflection") { left.reflection = note.reflection }
        if missed.contains("tags") { (left.tagged, left.untagged) = (note.tagged, note.untagged) }
        return left
    }

    private nonisolated static func surroundings(_ marks: [Highlight], in body: String, title: String) async -> [MacShare.Note.Mark] {
        let text = MarkedText(body, title: title)
        return marks.compactMap { mark in
            guard let quote = mark.quote, let index = text.passages.firstIndex(where: { $0.paragraph == mark.paragraph && $0.leaf == mark.leaf }) else { return nil }
            let words = text.texts[index], end = mark.start + quote.unicodeScalars.count
            guard mark.start >= 0, end <= words.count else { return nil }
            func string(_ part: ArraySlice<UnicodeScalar>) -> String {
                var view = String.UnicodeScalarView()
                view.append(contentsOf: part)
                return String(view)
            }
            return .init(id: mark.id, quote: quote, before: string(words[max(0, mark.start - 24)..<mark.start]), after: string(words[end..<min(words.count, end + 24)]), note: mark.note)
        }
    }
}
