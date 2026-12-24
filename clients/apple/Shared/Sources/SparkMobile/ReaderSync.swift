import Foundation
import SparkCore

/// How one open article joins its reading state with the service. `ReadingSync` decides when.
extension ReaderPage {
    // MARK: The place

    func reportSoon() {
        guard connection?.sync.isOn == true else { return }
        reporting?.cancel()
        reporting = Task { [weak self] in
            guard (try? await Task.sleep(for: .seconds(self?.connection?.sync.pauses.place ?? 4))) != nil else { return }
            // A place that is on its way arrives, although the text moves on meanwhile.
            Task { await self?.report() }
        }
    }

    /// The service keeps one place for each article, together with the paragraph notes, which go along unchanged.
    func report() async {
        while isReporting { try? await Task.sleep(for: .milliseconds(20)) }
        isReporting = true
        defer { isReporting = false }
        for _ in 0..<2 {
            guard let connection, connection.sync.isOn, let base = saved ?? document, let index = places[section], current.indices.contains(index) else { return }
            let place = SentPlace(section: section, paragraph: current[index].paragraph)
            guard place != SentPlace(section: base.section, paragraph: base.paragraph) else {
                connection.store.change(item.key, shows: false) { $0.unsent = nil }
                return
            }
            connection.store.change(item.key, shows: false) {
                $0.belongs(to: digest)
                $0.reported = place
            }
            do {
                let new = try await connection.writer.reading(base, section: place.section, paragraph: place.paragraph, marks: base.marks)
                guard !connection.ended, document?.rev == base.rev else { return }
                saved = new
                let isStill = places[self.section].flatMap { current.indices.contains($0) ? current[$0].paragraph : nil } == place.paragraph && self.section == place.section
                connection.store.change(item.key, shows: false) {
                    $0.belongs(to: digest)
                    ($0.seen, $0.own, $0.ownRev) = (new.version, new.version, new.rev)
                    // The person may have read on while this was on its way.
                    if isStill { $0.unsent = nil }
                }
                return
            } catch ReadingProblem.refused(409, _), ReadingProblem.lost {
                // Another device moved, or this one did and nobody told it. Reading again decides which place counts.
                await read()
            } catch {
                await connection.sync.failed(error, self, connection)
                return
            }
        }
    }

    /// The article leaves the screen, or the app does.
    public func leave() async {
        reporting?.cancel()
        await report()
        await connection?.sync.settle(item.key, on: self, leaving: true)
    }

    // MARK: Joining both sides

    /// The texts of one paragraph with the way into its Markdown.
    private struct Paragraphs {
        let texts: [ReadingSection: [String]]
        let passages: [ReadingSection: [Int: [Passage]]]
        private var maps = [ReadingSection: [Int: SourceMap?]]()

        init(_ texts: [ReadingSection: [String]], _ blocks: [ReadingSection: [ArticleBlock]]) {
            self.texts = texts
            passages = blocks.mapValues { Dictionary(grouping: Passage.all(in: $0), by: \.paragraph) }
        }

        mutating func map(_ section: ReadingSection, _ paragraph: Int) -> (map: SourceMap, passages: [Passage])? {
            guard let passages = passages[section]?[paragraph] else { return nil }
            if let known = maps[section]?[paragraph] { return known.map { ($0, passages) } }
            let map = texts[section].flatMap { $0.indices.contains(paragraph) ? SourceMap(paragraph: $0[paragraph], texts: passages.map(\.source)) : nil }
            maps[section, default: [:]][paragraph] = .some(map)
            return map.map { ($0, passages) }
        }
    }

    private nonisolated static func shown(_ marks: [String: ExactMark], _ texts: [ReadingSection: [String]],
                                          _ blocks: [ReadingSection: [ArticleBlock]]) -> [String: Spot] {
        var paragraphs = Paragraphs(texts, blocks), result = [String: Spot]()
        for (name, mark) in marks {
            guard let range = mark.range, let number = mark.paragraph, let (map, passages) = paragraphs.map(mark.section, number) else { continue }
            let spots = map.shown(range).compactMap { leaf, range -> Spot? in
                guard passages.indices.contains(leaf) else { return nil }
                let words = Array(ArticleText.plain(passages[leaf].source).unicodeScalars)
                guard range.upperBound <= words.count else { return nil }
                var text = String.UnicodeScalarView()
                text.append(contentsOf: words[range])
                return Spot(path: passages[leaf].path, range: range, quote: String(text), leaf: leaf)
            }
            guard var first = spots.first else { continue }
            first.more = Array(spots.dropFirst())
            result[name] = first
        }
        return result
    }

    /// Takes over what the service has. False when the text changed meanwhile.
    func join(_ state: PersonalState) async -> Bool {
        guard let connection, let document, let store else { return false }
        let erasures = store.erasures, takesMarks = connection.info.continuity?.supportsExactMarks == true
        let marks = takesMarks ? state.fields.marksByID ?? [:] : [:], (texts, blocks) = (paragraphs, blocks)
        let found = await marks.isEmpty ? [:] : Task.detached { Self.shown(marks, texts, blocks) }.value
        guard !connection.ended, self.document?.rev == document.rev else { return false }
        let own = keepsWords(document, connection), listed = connection.listed(item)
        guard store.erasures == erasures else { return false }
        var places = [UUID: Spot](), elsewhere = Set<UUID>()
        store.change(item.key, tells: false) { record in
            // The service was set back. Its numbers go on from the backup, so a lower one shows that only for a while.
            if let known = record.version, state.version < known || state.restored != record.restored { record.startOver() }
            record.restored = state.restored
            for (flag, value, known) in [(ReadingFlag.read, state.fields.read, listed.read), (.starred, state.fields.starred, listed.starred),
                                         (.later, state.fields.later, listed.later)] {
                record.join(flag, value ?? false, listed: known ?? false)
            }
            record.join(remark: state.fields.remark ?? "")
            if takesMarks {
                record.join(marks, found, keepsWords: own)
                for highlight in record.highlights {
                    guard let mark = marks[highlight.key] else { continue }
                    places[highlight.id] = found[highlight.key]
                    if mark.state == .moved, found[highlight.key] != nil { elsewhere.insert(highlight.id) }
                }
            }
            record.version = state.version
        }
        guard !connection.ended else { return false }
        let record = record
        if takesMarks {
            // Where the service knows a highlight, its place counts. The others are looked for here.
            var spots = Self.locate(record.highlights.filter { marks[$0.key] == nil }, in: self.blocks)
            spots.merge(places) { $1 }
            // The person has put this one there already.
            for id in confirming where record.highlights.contains(where: { $0.id == id }) { elsewhere.remove(id) }
            if spots != self.spots { self.spots = spots }
            if elsewhere != moved { moved = elsewhere }
        }
        join(state.fields.positions ?? [:])
        return true
    }

    /// Places of the drafts that are not on the screen, and pages of PDFs.
    private func join(_ positions: [String: PersonalPosition]) {
        guard let store else { return }
        store.change(item.key, shows: false) { record in
            for (name, position) in positions {
                if let section = ReadingSection(rawValue: name) {
                    guard section != self.section, let paragraph = position.paragraph, let place = reading(paragraph, in: section) else { continue }
                    let own = record.places[name]?.paragraph
                    guard own == nil || own == record.filed?[name], own != paragraph else { continue }
                    record.places[name] = place
                    self.places[section] = block(place, in: section)
                    record.filed = (record.filed ?? [:]).merging([name: paragraph]) { $1 }
                } else if let page = position.page, page > 0 {
                    let own = record.pages[name].map { $0 + 1 }
                    guard own == nil || own == record.filed?[name], own != page else { continue }
                    record.pages[name] = page - 1
                    record.filed = (record.filed ?? [:]).merging([name: page]) { $1 }
                }
            }
        }
    }

    // MARK: Sending what is missing

    func choices(leaving: Bool) -> WritingClient.Patch {
        let record = record
        var patch = WritingClient.Patch()
        func value(_ flag: LocalFlag?) -> Bool? { flag?.agreed == nil ? flag?.value : nil }
        (patch.read, patch.starred, patch.later) = (value(record.read), value(record.starred), value(record.later))
        if record.remarkWaits, record.reflection.unicodeScalars.count <= Self.reflectionLimit { patch.remark = record.reflection }
        guard leaving else { return patch }
        for section in sections {
            guard let place = record.places[section.rawValue], place.paragraph != record.filed?[section.rawValue] ?? 0 else { continue }
            patch.positions[section.rawValue] = PersonalPosition(section: section, paragraph: place.paragraph)
        }
        // The service keeps 32 places for one article.
        for data in files.values {
            let name = SparkTransport.fingerprint(data)
            guard patch.positions.count < 30, let page = record.pages[name], page + 1 != record.filed?[name] ?? 1 else { continue }
            patch.positions[name] = PersonalPosition(page: page + 1)
        }
        return patch
    }

    /// As much as the service takes for one remark.
    public static let reflectionLimit = 4000

    func trying(_ patch: WritingClient.Patch) {
        store?.change(item.key, shows: false) {
            if patch.read != nil { $0.read?.tried = true }
            if patch.starred != nil { $0.starred?.tried = true }
            if patch.later != nil { $0.later?.tried = true }
            if let remark = patch.remark { $0.remark = Agreement(agreed: $0.remark?.agreed ?? "", sent: remark) }
        }
    }

    func arrived(_ patch: WritingClient.Patch, _ version: Int) {
        store?.change(item.key) { record in
            for (flag, sent) in [(ReadingFlag.read, patch.read), (.starred, patch.starred), (.later, patch.later)] {
                guard let sent, let own = record[flag] else { continue }
                // It may have been changed again while this was on its way.
                record[flag] = own.value == sent ? LocalFlag(value: sent, was: sent, agreed: Date()) : LocalFlag(value: own.value, was: sent)
            }
            if let remark = patch.remark { record.remark = Agreement(agreed: remark) }
            for (name, position) in patch.positions {
                if let value = position.page ?? position.paragraph { record.filed = (record.filed ?? [:]).merging([name: value]) { $1 } }
            }
            record.version = version
        }
    }

    enum Step: Sendable {
        case mark(UUID, name: String, WritingClient.Patch.Mark)
        case note(UUID, name: String, String)
        case remove(String)

        var isRemoval: Bool { if case .remove = self { true } else { false } }
    }

    /// Every highlight that the service does not have as it is here.
    func steps() async -> [Step] {
        let record = record, spots = spots, (texts, blocks) = (paragraphs, blocks)
        var steps = (record.removed ?? [:]).keys.sorted().map(Step.remove)
        let placed = record.highlights.filter { ($0.agreed == nil || confirming.contains($0.id)) && !stuck.contains($0.id) && spots[$0.id] != nil }
        if !placed.isEmpty {
            let marks = await Task.detached { Self.sources(placed, spots, texts, blocks) }.value
            for highlight in placed {
                if let mark = marks[highlight.id] { steps.append(.mark(highlight.id, name: highlight.key, mark)) } else { stuck.insert(highlight.id) }
            }
        }
        for highlight in record.highlights where highlight.agreed != nil && highlight.waits && !confirming.contains(highlight.id) {
            steps.append(.note(highlight.id, name: highlight.key, highlight.note))
        }
        return steps
    }

    private nonisolated static func sources(_ highlights: [Highlight], _ spots: [UUID: Spot], _ texts: [ReadingSection: [String]],
                                            _ blocks: [ReadingSection: [ArticleBlock]]) -> [UUID: WritingClient.Patch.Mark] {
        var paragraphs = Paragraphs(texts, blocks), result = [UUID: WritingClient.Patch.Mark]()
        for highlight in highlights {
            guard let spot = spots[highlight.id],
                  let number = paragraphs.passages[highlight.section]?.first(where: { $0.value.contains { $0.path == spot.path } })?.key,
                  let (map, passages) = paragraphs.map(highlight.section, number) else { continue }
            let ranges = spot.all.compactMap { part in
                passages.firstIndex { $0.path == part.path }.flatMap { map.source(leaf: $0, part.range)?.range }
            }
            guard ranges.count == spot.all.count, let low = ranges.map(\.lowerBound).min(), let high = ranges.map(\.upperBound).max(),
                  let quote = map.quote(low..<high) else { continue }
            result[highlight.id] = .init(section: highlight.section, paragraph: number, range: low..<high, quote: quote, note: highlight.note)
        }
        return result
    }

    static func patch(_ steps: [Step]) -> WritingClient.Patch {
        var patch = WritingClient.Patch()
        for step in steps {
            switch step {
            case .mark(_, let name, let mark): patch.marks[name] = mark
            case .note(_, let name, let note): patch.notes[name] = note
            case .remove(let name): patch.removed.append(name)
            }
        }
        return patch
    }

    func trying(_ steps: [Step]) {
        store?.change(item.key, shows: false) { record in
            for step in steps {
                let (id, note): (UUID, String)
                switch step {
                case .mark(let each, _, let mark): (id, note) = (each, mark.note)
                case .note(let each, _, let words): (id, note) = (each, words)
                case .remove: continue
                }
                if let index = record.highlights.firstIndex(where: { $0.id == id }) { record.highlights[index].sent = note }
            }
        }
    }

    func arrived(_ steps: [Step], _ version: Int) {
        store?.change(item.key) { record in
            func agree(_ id: UUID, _ name: String, _ note: String) {
                if let index = record.highlights.firstIndex(where: { $0.id == id }) {
                    (record.highlights[index].agreed, record.highlights[index].sent) = (note, nil)
                } else if record.removed?[name] != nil {
                    // Taken away while it was on its way.
                    record.removed = (record.removed ?? [:]).merging([name: [note]]) { $1 }
                }
            }
            for step in steps {
                switch step {
                case .mark(let id, let name, let mark): agree(id, name, mark.note)
                case .note(let id, let name, let note): agree(id, name, note)
                case .remove(let name): record.removed?[name] = nil
                }
            }
            if record.removed?.isEmpty == true { record.removed = nil }
            record.version = version
        }
        for case .mark(let id, _, _) in steps {
            confirming.remove(id)
            moved.remove(id)
        }
    }

    /// The service did not take these, so they stay on this phone.
    func refuse(_ steps: [Step]) {
        for step in steps {
            switch step {
            case .mark(let id, _, _), .note(let id, _, _): stuck.insert(id)
            case .remove(let name): store?.change(item.key, tells: false) { $0.removed?[name] = nil }
            }
        }
    }

    // MARK: What the person decides

    /// Keeps a highlight where its words stand now.
    public func confirmPlace(_ id: UUID) {
        guard moved.contains(id), let connection else { return }
        confirming.insert(id)
        moved.remove(id)
        Task { await connection.sync.settle(item.key, on: self) }
    }
}

extension ReadingRecord {
    /// `listed` is what the lists say, which may be older.
    mutating func join(_ flag: ReadingFlag, _ service: Bool, listed: Bool) {
        if let own = self[flag] {
            if own.value == service {
                if own.agreed == nil { self[flag] = LocalFlag(value: service, was: service, agreed: Date()) }
            } else if own.agreed != nil {
                self[flag] = LocalFlag(value: service, was: service, agreed: Date())
            }
        } else if service != listed {
            self[flag] = LocalFlag(value: service, was: service, agreed: Date())
        }
    }

    mutating func join(remark service: String) {
        let known = remark ?? Agreement()
        if reflection == service {
            if !service.isEmpty || remark != nil { remark = Agreement(agreed: service) }
        } else if known.knows(service) {
            remark = Agreement(agreed: service)
        } else if reflection == known.agreed {
            // Words that were only sent do not count: the service may have refused them because of these.
            (reflection, remark) = (service, Agreement(agreed: service))
        } else {
            // Both were written. The one of the service comes first, as it is on every other device.
            if !reflection.contains(service) { reflection = service.contains(reflection) ? service : service + "\n\n" + reflection }
            remark = Agreement(agreed: service)
        }
    }

    mutating func join(_ marks: [String: ExactMark], _ found: [String: Spot], keepsWords: Bool) {
        for (name, notes) in removed ?? [:] {
            // Gone there as well, or worth keeping because another device wrote something since.
            if marks[name].map({ !notes.contains($0.note) }) ?? true { removed?[name] = nil }
        }
        if removed?.isEmpty == true { removed = nil }
        var copies = [Highlight](), gone = Set<UUID>()
        for index in highlights.indices {
            let own = highlights[index]
            guard let mark = marks[own.key] else {
                if own.agreed == nil { continue }
                // Deleted elsewhere. What was written here since is kept, and goes back.
                if own.waits { (highlights[index].agreed, highlights[index].sent) = (nil, nil) } else { gone.insert(own.id) }
                continue
            }
            if own.note != mark.note, own.agreed != mark.note, own.sent != mark.note {
                // The name of a new one is on the service, so its first note did arrive. Any later note may have been refused.
                if own.agreed != own.note, own.agreed != nil || own.sent != own.note {
                    copies.append(own.copy(note: own.note))
                    highlights[index].doubled = true
                }
                (highlights[index].note, highlights[index].updated) = (mark.note, mark.updated)
            }
            (highlights[index].agreed, highlights[index].sent) = (mark.note, nil)
            if keepsWords, let quote = found[own.key]?.quote { highlights[index].quote = quote }
        }
        highlights.removeAll { gone.contains($0.id) }
        let known = Set(highlights.map(\.key)), ids = Set(highlights.map(\.id))
        for (name, mark) in marks.sorted(by: { $0.key < $1.key }) where !known.contains(name) && removed?[name] == nil {
            let id = UUID(uuidString: name).flatMap { ids.contains($0) ? nil : $0 } ?? UUID(), spot = found[name]
            highlights.append(Highlight(id: id, section: mark.section, paragraph: mark.paragraph ?? 0, leaf: spot?.leaf ?? 0,
                                        start: spot?.range.lowerBound ?? 0, seal: PassageSeal(spot?.quote ?? ""),
                                        quote: keepsWords ? spot?.quote ?? mark.quote.map(ArticleText.plain) : nil, note: mark.note,
                                        created: mark.updated, updated: mark.updated, name: id.uuidString == name ? nil : name, agreed: mark.note))
        }
        highlights += copies
    }
}

private extension ExactMark {
    var updated: Date { Date(timeIntervalSince1970: Double(updatedAt ?? 0)) }
}
