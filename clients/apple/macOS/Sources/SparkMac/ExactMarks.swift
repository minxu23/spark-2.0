import Foundation
import Observation
import SparkCore
import SparkMobile

/// Marks on exact words of one material at a service, which the phone and the Web show as well.
/// The service has the only copy. One change is sent at a time, and what could not be sent stays here for another try.
@MainActor @Observable
final class ExactMarksModel {
    /// Words selected on the screen.
    struct Selection: Equatable {
        let section: ReadingSection
        let path: [Int]
        let range: Range<Int>
    }

    struct Place: Equatable, Sendable {
        let section: ReadingSection
        let paragraph: Int
        let range: Range<Int>
        let quote: String

        init(_ section: ReadingSection, _ source: MarkPlaces.Source) {
            (self.section, paragraph, range, quote) = (section, source.paragraph, source.range, source.quote)
        }

        init?(_ mark: ExactMark) {
            guard let range = mark.range, let paragraph = mark.paragraph, let quote = mark.quote else { return nil }
            (section, self.paragraph, self.range, self.quote) = (mark.section, paragraph, range, quote)
        }

        func wire(_ note: String) -> [String: any Sendable] {
            ["section": section.rawValue, "paragraph": paragraph, "start": range.lowerBound, "end": range.upperBound, "quote": quote, "note": note]
        }
    }

    enum Change: Equatable {
        case add(String, Place, note: String)
        /// `base` is the note as it was when the person began to write.
        case note(String, String, base: String, was: Place?)
        case remove(String, base: String)
        case confirm(String)

        var note: String? {
            switch self {
            case .add(_, _, let note): note.isEmpty ? nil : note
            case .note(_, let note, _, _): note
            case .remove, .confirm: nil
            }
        }
    }

    struct Editing: Equatable {
        let id: String
        var text: String
        var base: String
        let was: Place?
        var words: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
        var isChanged: Bool { words != base.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    static let limit = 500
    static let noteLimit = 2000

    private(set) var marks = [String: ExactMark]()
    private(set) var spots = [String: Spot]()
    private(set) var blocks = [ReadingSection: [ArticleBlock]]()
    private(set) var version = 0
    private(set) var busy = false
    private(set) var notice = ""
    /// Not sent yet, because the service did not answer.
    private(set) var pending: Change?
    /// Notes that have no place any more.
    private(set) var kept = [String]()
    var editing: Editing?
    var selection: Selection?

    @ObservationIgnored private var places: MarkPlaces?
    @ObservationIgnored private var rev = 0
    @ObservationIgnored private var restored: String?
    @ObservationIgnored private var generation = UUID()

    static func available(_ link: ServiceLink) -> Bool {
        link.info.continuity?.supportsExactMarks == true && ["owner", "member"].contains(link.info.role)
    }

    var isUnsaved: Bool { pending != nil || !kept.isEmpty || editing?.isChanged == true }
    /// Everything the person wrote that the service does not have.
    var unsavedText: String {
        ([pending?.note, editing.flatMap { $0.isChanged ? $0.words : nil }].compactMap { $0 } + kept)
            .filter(SparkText.hasVisibleText).joined(separator: "\n")
    }

    /// In the order of the text. What was not found again comes last.
    var ordered: [(id: String, mark: ExactMark)] {
        func rank(_ mark: ExactMark) -> [Int] {
            [mark.range == nil ? 1 : 0, mark.section == .summary ? 0 : 1, mark.paragraph ?? 0, mark.start ?? 0]
        }
        return marks.map { (id: $0.key, mark: $0.value, rank: rank($0.value)) }
            .sorted { $0.rank == $1.rank ? $0.id < $1.id : $0.rank.lexicographicallyPrecedes($1.rank) }
            .map { ($0.id, $0.mark) }
    }

    func reset() {
        generation = UUID()
        (marks, spots, blocks, version, busy, notice, pending, kept) = ([:], [:], [:], 0, false, "", nil, [])
        (editing, selection, places, rev, restored) = (nil, nil, nil, 0, nil)
    }

    /// The text that the marks stand in.
    func open(_ reader: PersonalReader) {
        guard places == nil || rev != reader.rev else { return }
        let texts: [ReadingSection: String] = [.body: reader.body, .summary: reader.summary]
        blocks = texts.mapValues { ArticleBlock.parse($0) }
        places = MarkPlaces(texts.mapValues { SparkText.paragraphs($0) }, blocks)
        rev = reader.rev
        selection = nil
    }

    /// Takes over what the service has.
    func take(_ reply: PersonalStateReply) async {
        // Places in another text would point at the wrong words. The page notices the new text by itself.
        guard let places, reply.rev == nil || reply.rev == rev else { return }
        let token = generation, marks = reply.marks
        let found = await Task.detached { places.shown(marks) }.value
        // After a restore from a backup the numbers may go back.
        guard token == generation, reply.version >= version || reply.restored != restored else { return }
        (version, restored) = (reply.version, reply.restored)
        if self.marks != marks { self.marks = marks }
        if spots != found { spots = found }
        guard let editing, !editing.isChanged, marks[editing.id]?.note != editing.base else { return }
        guard let mark = marks[editing.id] else {
            self.editing = nil
            return
        }
        self.editing = Editing(id: editing.id, text: mark.note, base: mark.note, was: Place(mark))
    }

    /// The part of each mark that one text of the screen shows.
    func shown(_ section: ReadingSection, _ path: [Int]) -> [(id: String, range: Range<Int>, noted: Bool)] {
        spots.compactMap { id, spot in
            guard let mark = marks[id], mark.section == section, let range = spot.range(at: path) else { return nil }
            return (id, range, !mark.note.isEmpty)
        }.sorted { $0.id < $1.id }
    }

    /// The change that marks the selected words, or the mark that stands there already.
    func marking() -> (change: Change?, id: String)? {
        guard let selection, let source = places?.source(selection.section, path: selection.path, range: selection.range) else {
            notice = "这些文字在原文里对不上，不能划线。可以少选一些再试。"
            return nil
        }
        let place = Place(selection.section, source)
        if let same = marks.first(where: { Place($0.value) == place }) { return (nil, same.key) }
        guard marks.count < Self.limit else {
            notice = "每篇最多 \(Self.limit) 条划线。"
            return nil
        }
        let id = UUID().uuidString.lowercased()
        return (.add(id, place, note: ""), id)
    }

    /// The note that is being written while its mark was deleted on another device. Saving it brings the mark back.
    var orphan: Editing? { editing.flatMap { marks[$0.id] == nil ? $0 : nil } }

    func edit(_ id: String) {
        guard editing?.id != id, let mark = marks[id] else { return }
        editing = Editing(id: id, text: mark.note, base: mark.note, was: Place(mark))
    }

    /// The note in the editor as a change, or nil when there is nothing to save.
    func written() -> Change? {
        guard let editing, editing.isChanged, editing.words.unicodeScalars.count <= Self.noteLimit else { return nil }
        return .note(editing.id, editing.words, base: editing.base, was: editing.was)
    }

    func removal(_ id: String) -> Change? { marks[id].map { .remove(id, base: $0.note) } }

    func forgetKept() { kept = [] }

    /// What the page needs for a change besides this model.
    struct Door {
        let link: ServiceLink
        let origin: ReviewOrigin
        let authorize: @MainActor () async throws -> Void
        let state: @MainActor () async throws -> PersonalStateReply
    }

    /// Sends a change and reads the marks again. It throws only when access can't be confirmed.
    func perform(_ change: Change, through door: Door) async throws {
        guard !busy, pending == nil || pending == change else { return }
        let token = generation
        (busy, notice, pending) = (true, "", change)
        defer { if token == generation { busy = false } }
        if case .note(let id, let words, _, _) = change, editing?.id == id, editing?.words == words { editing = nil }
        // The marks may have been read again since the person began.
        var next = joined(change)
        pending = next
        for _ in 0..<4 {
            guard let change = next, token == generation else { break }
            // The same request again after a lost reply is made once.
            let payload = payload(change, door), base = version
            do {
                let receipt: PersonalSheet.Receipt = try await ReviewDelivery.send {
                    try await door.authorize()
                    return try await door.link.api.call("personal_patch", payload)
                }
                guard token == generation else { return }
                guard receipt.version > base else { throw ServiceConnection.Failure(code: 0) }
                pending = nil
                await take(try await door.state())
                return
            } catch let error as ServiceConnection.Failure where error.code == 409 {
                do {
                    let state = try await door.state()
                    guard token == generation else { return }
                    if let now = state.rev, now != rev {
                        // The page closes itself when it notices the new text, and keeps what was written.
                        notice = "原文刚更新过，请重新打开资料后再划线。"
                        return
                    }
                    await take(state)
                    guard token == generation else { return }
                    next = joined(change)
                    pending = next
                } catch {
                    return try wait(error, token)
                }
            } catch let error as ServiceConnection.Failure where [400, 413].contains(error.code) {
                guard token == generation else { return }
                if let note = change.note { kept.append(note) }
                pending = nil
                notice = error.reason == "storage_limit" ? "你的存储空间已满，没有保存。" : error.code == 413 ? "每篇最多 \(Self.limit) 条划线，这一条没有保存。" : "服务没有接受这处改动。"
                return
            } catch {
                return try wait(error, token)
            }
        }
        if next != nil, token == generation { notice = "另一台设备正在修改，请稍后重试。" }
    }

    private func wait(_ error: Error, _ token: UUID) throws {
        guard token == generation, !(error is CancellationError) else { return }
        guard ReviewFailure(error) == .retry else { throw error }
        notice = pending == nil ? "已保存，但暂时没有重新读取。" : "暂时连不上服务，改动还没有保存。"
    }

    private func payload(_ change: Change, _ door: Door) -> [String: any Sendable] {
        var payload: [String: any Sendable] = ["target": ["kind": door.origin.kind, "id": door.origin.id], "sourceRev": door.origin.rev,
                                               "baseVersion": version, "request": UUID().uuidString]
        switch change {
        case .add(let id, let place, let note): payload["set"] = ["marksByID": [id: place.wire(note)]]
        case .note(let id, let note, _, _): payload["set"] = ["marksByID": [id: ["note": note]]]
        case .remove(let id, _): payload["remove"] = ["marksByID." + id]
        case .confirm(let id):
            if let mark = marks[id], let place = Place(mark) { payload["set"] = ["marksByID": [id: place.wire(mark.note)]] }
        }
        return payload
    }

    /// What is left of a change after another device was faster. Nil when nothing has to be sent.
    private func joined(_ change: Change) -> Change? {
        switch change {
        case .add(let id, _, _):
            return marks[id] == nil ? change : nil
        case .confirm(let id):
            return marks[id]?.state == .moved ? change : nil
        case .remove(let id, let base):
            guard let mark = marks[id] else { return nil }
            if mark.note == base { return change }
            notice = "另一台设备刚改过这条笔记，所以没有删除，请核对。"
            return nil
        case .note(let id, let note, let base, let was):
            let mark = marks[id]
            if mark?.note == note { return nil }
            if mark?.note == base { return change }
            notice = mark == nil ? "这条划线在另一台设备上删掉了。你写的笔记还留着，请核对。" : "另一台设备也改过这条笔记，两份都留着，请核对。"
            if let place = mark.map(Place.init) ?? was {
                return .add(mark == nil ? id : UUID().uuidString.lowercased(), place, note: note)
            }
            kept.append(note)
            return nil
        }
    }
}
