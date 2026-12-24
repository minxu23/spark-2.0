import Foundation
import SparkCore

/// Notes that Mac and Web keep for a whole paragraph, those from before an edit, and the sources of a report.
/// They live on the service only, so a change counts once the service has taken it.
extension ReaderPage {
    static let markLimit = 2000

    /// Whether the person may change paragraph notes here.
    public var canEditMarks: Bool { connection.map { $0.canWrite && $0.info.reading == true } ?? false }

    func loadEarlier() async {
        guard let connection, canEditMarks, connection.info.readingEarlier == true, item.kind == .doc, let document else { return }
        // Without them the article reads as before, and opening it again asks again.
        guard let new = try? await connection.client.earlier(id: item.id), !connection.ended, self.document?.rev == document.rev, new.rev == document.rev else { return }
        if earlier != new { earlier = new }
    }

    /// Shows the articles that a report of this phone was made of, in the way of a report of a service.
    func loadSources() async {
        guard let connection, connection.isLocal, let library = connection.session?.library, let sources = try? await library.sources(of: item.id) else { return }
        let all: [[String: Any]] = sources.map { source in source.map { ["state": "current", "kind": "doc", "id": $0.id, "title": $0.title] } ?? ["state": "unavailable"] }
        guard let data = try? JSONSerialization.data(withJSONObject: ["id": item.id, "rev": 1, "sources": all] as [String: Any]),
              let new = try? JSONDecoder().decode(ReportOrigin.self, from: data), !connection.ended, origin != new else { return }
        origin = new
    }

    /// Whether this is a report. Nil when the service did not say.
    @discardableResult func loadOrigin() async -> Bool? {
        guard let connection, item.kind == .doc, document != nil else { return nil }
        guard connection.info.reports?.isSupported == true else {
            await loadSources()
            return false
        }
        do {
            let new = try await connection.client.report(item.id)
            if !connection.ended, document != nil, origin != new { origin = new }
            isReport = true
            // Some of its words may belong to others, who can take them back.
            connection.store.dropQuotes(item.key)
            return true
        } catch ReadingProblem.refused(404, _) {
            // An article that is no report.
            (origin, isReport) = (nil, false)
            return false
        } catch {}
        return nil
    }

    /// The article of a passage that this report quotes, opened there.
    public func page(of source: ReportOrigin.Source) -> ReaderPage? {
        guard let connection, let kind = source.kind, let id = source.id else { return nil }
        let page = connection.page(kind: kind, id: id, title: source.title ?? "", updated: 0)
        if let passage = source.passage { page.jump(to: passage) }
        return page
    }

    public func previousEdition() -> ReaderPage? {
        guard let id = origin?.previous else { return nil }
        return connection?.page(kind: .doc, id: id, title: "", updated: 0)
    }

    // MARK: Paragraph notes

    public func forgetMarkProblem() { markProblem = nil }

    /// Changes one note. Empty words take it away.
    public func change(_ mark: ReadingMark, to note: String) async -> Bool {
        let new = ReadingMark(section: mark.section, paragraph: mark.paragraph, note: note)
        return await rewrite { marks in
            if note.isEmpty { return marks.contains(mark) ? .save(marks.filter { $0 != mark }) : .done }
            if let index = marks.firstIndex(of: mark) {
                var marks = marks
                marks[index] = new
                return .save(marks)
            }
            return marks.contains(new) ? .done : .refuse("这条批注刚在另一台设备上改过，没有保存。请看最新内容再改。")
        }
    }

    /// Attaches a note of a former text to a paragraph of this one. A paragraph holds one note, so a second one is added to it.
    public func putBack(_ note: EarlierNotes.Item, at paragraph: Int, in section: ReadingSection) async -> Bool {
        let done = await rewrite(settled: [note.id]) { marks in
            var marks = marks
            if let index = marks.firstIndex(where: { $0.section == section && $0.paragraph == paragraph }) {
                let there = marks[index].note
                // Already there when the first reply was lost.
                guard there != note.note, !there.hasSuffix("\n\n" + note.note) else { return .save(marks) }
                let both = there.isEmpty ? note.note : there + "\n\n" + note.note
                guard both.unicodeScalars.count <= Self.markLimit else { return .refuse("这一段已有批注，两条合起来超过 \(Self.markLimit) 字，没有放回。") }
                marks[index] = ReadingMark(section: section, paragraph: paragraph, note: both)
            } else {
                guard marks.count < 100 else { return .refuse("这篇已经有 100 条段落批注，没有放回。") }
                marks.append(ReadingMark(section: section, paragraph: paragraph, note: note.note))
            }
            return .save(marks)
        }
        return await settled(note, done)
    }

    public func discard(_ note: EarlierNotes.Item) async -> Bool {
        await settled(note, await rewrite(settled: [note.id]) { .save($0) })
    }

    private func settled(_ note: EarlierNotes.Item, _ done: Bool) async -> Bool {
        if done, let old = earlier {
            earlier = EarlierNotes(rev: old.rev, version: old.version, more: old.more, items: old.items.filter { $0.id != note.id })
        }
        if !done || earlier?.more == true { await loadEarlier() }
        return done
    }

    /// The paragraph the person is reading, for a note whose own paragraph is gone.
    public var paragraph: Int? { place.flatMap { current.indices.contains($0) ? current[$0].paragraph : nil } ?? current.first?.paragraph }

    public func words(of paragraph: Int, in section: ReadingSection) -> String? {
        quote(of: ReadingMark(section: section, paragraph: paragraph, note: ""))
    }

    private enum Change { case save([ReadingMark]), done, refuse(String) }

    private static func place(_ mark: ReadingMark) -> String { mark.section.rawValue + "/\(mark.paragraph)" }

    /// What was typed for this paragraph before Spark was ended or the connection broke off.
    /// It only takes the place of the note while the note and the paragraph are still the same.
    public func unsavedNote(_ mark: ReadingMark) -> TypedNote? {
        guard var typed = record.typed?[Self.place(mark)] else { return nil }
        typed.fits = typed.note == mark.note && typed.quote == quote(of: mark)
        return typed
    }

    /// Nil once it was saved or given up.
    public func keepUnsaved(_ words: String?, for mark: ReadingMark) {
        let quote = quote(of: mark)
        connection?.store.change(item.key, shows: false) {
            var all = $0.typed ?? [:]
            all[Self.place(mark)] = words.map { TypedNote(words: $0, note: mark.note, quote: quote) }
            $0.typed = all.isEmpty ? nil : all
        }
    }

    /// The service replaces the whole list, so every try starts from the list it has now.
    private func rewrite(settled: [String] = [], _ change: ([ReadingMark]) -> Change) async -> Bool {
        guard let connection, canEditMarks, let rev = document?.rev, !savingMark else { return false }
        (savingMark, markProblem) = (true, nil)
        reporting?.cancel()
        while isReporting { try? await Task.sleep(for: .milliseconds(20)) }
        isReporting = true
        defer {
            (savingMark, isReporting) = (false, false)
            reportSoon()
        }
        for _ in 0..<3 {
            guard !connection.ended, let base = saved ?? document else { return false }
            guard base.rev == rev else {
                // A number of a paragraph means nothing in another text.
                markProblem = "正文刚刚更新过，没有保存。请看最新内容再改。"
                return false
            }
            let marks: [ReadingMark]
            switch change(base.marks) {
            case .save(let new): marks = new
            case .done: return true
            case .refuse(let words):
                markProblem = words
                return false
            }
            do {
                let new = try await connection.writer.reading(base, section: base.section, paragraph: base.paragraph, marks: marks, settled: settled)
                guard !connection.ended, document?.rev == rev else { return false }
                (document, saved) = (new, nil)
                connection.store.change(item.key, shows: false) {
                    $0.belongs(to: digest)
                    ($0.seen, $0.own, $0.ownRev) = (max($0.seen, new.version), new.version, new.rev)
                }
                return true
            } catch ReadingProblem.refused(409, _), ReadingProblem.lost {
                await read()
                if let problem {
                    markProblem = "没有确认保存。" + problem
                    return false
                }
            } catch {
                markProblem = "没有保存。" + MobileSession.message(error)
                await connection.session?.check(error, from: connection)
                return false
            }
        }
        markProblem = "另一台设备正在改同一篇，没有保存，请稍后再试。"
        return false
    }
}

/// What the person typed for a paragraph and has not saved.
public struct TypedNote: Codable, Sendable, Equatable {
    public let words: String
    /// The note and the paragraph that the person saw.
    let note: String
    let quote: String?
    public internal(set) var fits = true

    private enum CodingKeys: CodingKey { case words, note, quote }
}
