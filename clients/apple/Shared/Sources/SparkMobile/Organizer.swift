import Foundation
import Observation
import SparkCore

/// Gets things done in the library of this phone at a word of the person, after the organizer of Spark 1.0 and of the Android app (`Organizer.kt`).
/// A model turns the word into plans and this phone finds the articles. Small changes are made at once, all others wait for a tap on their card.
/// Everything that was done is written down before it happens and can be taken back. Nothing here deletes anything or sends it to others.
@MainActor @Observable public final class Organizer {
    /// One change of a text or a field, as the person sees it.
    public struct Sample: Sendable, Equatable { public let before, old, new, after: String }

    public struct Row: Sendable, Equatable, Identifiable {
        public let id, title: String
        public internal(set) var about: String
        public internal(set) var samples = [Sample]()
        /// Whether there is an article to open.
        public internal(set) var isArticle = true
    }

    /// What a plan would do now.
    public struct Preview: Sendable, Equatable {
        public let title, words: String
        public internal(set) var rows = [Row]()
        /// So many articles would change.
        public internal(set) var count = 0
        /// Why it cannot be done.
        public internal(set) var blocked: String?
        /// Only looks something up.
        public internal(set) var isAnswer = false
        /// The text that a note gets, and the one it has.
        public internal(set) var note, earlier: String?
        /// What the button says that does it.
        public internal(set) var button = "执行"
    }

    public struct Card: Sendable, Identifiable {
        public let id = UUID()
        /// Nil when Spark did not take the plan over.
        public internal(set) var preview: Preview?
        public internal(set) var problem: String?
        /// What was made of it, by its identifier.
        public internal(set) var operation: UUID?
        public internal(set) var isRunning = false
        public internal(set) var isDismissed = false
        /// It needed no tap.
        public internal(set) var isDirect = false
        var plan: AgentPlan?
        /// As the model wrote it, for the next question.
        var source = ""
        /// The articles that the person saw, and the state of their texts.
        var seen = [String: Int]()
        var offer: Subscriptions.Offer?
        var articles = [Episodes.Plan.Article]()
        public var canRun: Bool { plan != nil && !isRunning && !isDismissed && operation == nil && preview.map { $0.blocked == nil && !$0.isAnswer } == true }
    }

    public struct Message: Sendable, Identifiable {
        public let id = UUID()
        public let isMine: Bool
        public let text: String
        public internal(set) var cards = [Card]()
        /// The answer to a question about the articles.
        public internal(set) var turn: Discussion.Turn?
        /// The model that was asked, and how often.
        var model = "", questions = 0
    }

    /// What was done, for taking it back.
    public struct Operation: Codable, Sendable, Identifiable, Equatable {
        public let id: UUID
        public let at: Date
        public let title: String
        /// Which articles, in words.
        public let about: String
        public internal(set) var result = ""
        /// The model that understood it, and how often it was asked for that. No service says what one question cost.
        public internal(set) var model = "", questions = 0
        public internal(set) var isUndone = false
        /// What did not work when it was taken back.
        public internal(set) var remark = ""
        var fold: FoldRule?
        /// Where the rule that was taken away stood.
        var place: Int?
        var tags: [String: Tags]?
        var marked: [String]?, mark: AgentPlan.Mark?, isOn: Bool?
        var feeds: [UUID: String]?, name: String?
        var article: String?, note: String?, earlier: String?
        /// The account that the earlier thoughts came from. They must not reach another one.
        var origin: String?
        /// Its earlier texts lie in a file of their own.
        var hasTexts: Bool?
        /// The article that was collected, or the report that is being written.
        var made: String?, isReport: Bool?
        /// The address of the subscription.
        var subscribed: String?
        /// The summaries that were asked for, by their articles.
        var jobs: [String: UUID]?
    }

    struct Tags: Codable, Sendable, Equatable { let added, gone: [String] }

    /// What a change replaced in an article: the text below the summary, or one field. It is only taken back while what the change made of it still stands there.
    private struct Earlier: Codable {
        let id: String
        /// Nil for the text.
        let field: AgentPlan.Field?
        let old: String
        /// The fingerprint of what stands there since.
        let made: String
        /// The exact time of `old`, when that is a day.
        let at: Int?
    }

    /// Something that was asked for and is not possible.
    public struct Refusal: Codable, Sendable, Identifiable, Equatable {
        public let id: UUID
        public let at: Date
        public let asked, reason: String
        public let count: Int
    }

    /// More articles at once wait for a tap.
    public nonisolated static let mostDirect = AgentPlan.mostDirect
    nonisolated static let cannot = "这个我做不了"
    /// Whether a word of the model begins by saying that it cannot do this. Small models do not keep to the exact words.
    nonisolated static func refuses(_ words: String) -> Bool { words.split(separator: "。", maxSplits: 1).first?.contains(/做不了|做不到|没法替你|没有这个功能/) == true }
    nonisolated static let rounds = 3, mostListed = 120, mostReads = 5
    /// So much of the library goes to the model for one word of the person.
    private nonisolated static let mostData = 24_000, mostCalls = 8, mostOperations = 30, mostRefusals = 100
    /// So many articles are looked through for summaries that are missing.
    private nonisolated static let mostSearched = 300
    public nonisolated static let longest = Discussion.longest

    public private(set) var messages = [Message]()
    public private(set) var isAsking = false
    public private(set) var status = ""
    public private(set) var problem: String? { didSet { if problem != nil { news += 1 } } }
    /// Grows with every message, so that the page shows it.
    public private(set) var news = 0
    /// The newest first.
    public private(set) var operations = [Operation]()
    public private(set) var undoing = Set<UUID>()
    public private(set) var refusals = [Refusal]()
    /// What the person is writing. A word without an answer stays here.
    public var draft = ""
    public var assistant: Assistant { episodes.assistant }

    @ObservationIgnored private unowned let episodes: Episodes
    @ObservationIgnored private var work: Task<Bool, Never>?
    /// One change after the other, or the record of one would be lost under that of the next.
    @ObservationIgnored private var last: Task<Void, Never>?
    @ObservationIgnored private var loaded = false
    /// The model knows articles by short numbers, which last as long as the conversation.
    @ObservationIgnored private var numbers = [String]()
    @ObservationIgnored private let folder: URL
    private var library: LocalLibrary { episodes.library }
    private var rules: [FoldRule] { connection?.folded.rules ?? [] }
    private var connection: Connection? {
        episodes.session?.openLibrary()
        return episodes.session?.local
    }

    init(_ episodes: Episodes) { (self.episodes, folder) = (episodes, episodes.library.root.appending(path: "Organizer")) }

    // MARK: Files

    public func load() { read() }

    /// False while the phone is locked, so that an unread record is never written over.
    @discardableResult private func read() -> Bool {
        guard !loaded else { return true }
        func all<Value: Decodable>(_ name: String) throws -> [Value] {
            do {
                let data = try Data(contentsOf: folder.appending(path: name))
                // Nothing for a file that is there and cannot be understood.
                return (try? JSONDecoder().decode([Value].self, from: data)) ?? []
            } catch CocoaError.fileReadNoSuchFile { return [] }
        }
        guard let done: [Operation] = try? all("operations.json"), let refused: [Refusal] = try? all("refusals.json") else { return false }
        (operations, refusals, loaded) = (done, refused, true)
        return true
    }

    private func put(_ data: Data, _ name: String) throws {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: folder.appending(path: name), options: LocalLibrary.options)
        } catch { throw LocalLibrary.Problem.disk }
    }

    /// False when there is no room, and then nothing is done that could not be taken back.
    private func keep(_ new: [Operation]) -> Bool {
        guard read() else { return false }
        let kept = Array(new.prefix(Self.mostOperations))
        guard let data = try? JSONEncoder().encode(kept), (try? put(data, "operations.json")) != nil else { return false }
        operations = kept
        let names = Set(kept.filter { $0.hasTexts == true }.map { $0.id.uuidString + ".texts" })
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasSuffix(".texts") && !names.contains(name) { try? FileManager.default.removeItem(at: folder.appending(path: name)) }
        return true
    }

    private func note(_ refusal: String, asked: String) {
        guard read() else { return }
        func start(_ text: String) -> String { String(text.filter { !$0.isWhitespace }.prefix(60)) }
        let old = refusals.first { start($0.asked) == start(asked) }
        refusals = Array(([Refusal(id: old?.id ?? UUID(), at: .now, asked: asked.short(300), reason: refusal.short(300), count: (old?.count ?? 0) + 1)] + refusals.filter { $0.id != old?.id }).prefix(Self.mostRefusals))
        keepRefusals()
    }

    public func forget(refusal id: UUID) {
        refusals.removeAll { $0.id == id }
        keepRefusals()
    }

    private func keepRefusals() { if loaded, let data = try? JSONEncoder().encode(refusals) { try? put(data, "refusals.json") } }

    // MARK: Asking

    /// Goes on when the person leaves the page. True when there is an answer.
    @discardableResult public func ask(_ text: String) async -> Bool {
        let asked = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !asked.isEmpty, !isAsking else { return false }
        guard asked.count <= Self.longest else {
            problem = "一次不要超过\(Self.longest)字。"
            return false
        }
        let mine = Message(isMine: true, text: asked)
        messages.append(mine)
        (isAsking, problem, status) = (true, nil, "正在想…")
        episodes.asking += 1
        let task = Task {
            defer {
                episodes.asking -= 1
                (isAsking, status) = (false, "")
            }
            read()
            do {
                let answer = try await answer(asked)
                messages.append(answer)
                news += 1
                if draft.trimmingCharacters(in: .whitespacesAndNewlines) == asked { draft = "" }
                for card in answer.cards where card.isDirect { run(card.id) }
                return true
            } catch {
                // It was not answered, so it goes back into the field.
                messages.removeAll { $0.id == mine.id }
                if draft.allSatisfy(\.isWhitespace) { draft = asked }
                problem = Task.isCancelled ? nil : (error as? ModelClient.Interrupted).map { _ in "网络断了，没有收到回答。连上后请再发一次。" } ?? Episodes.words(for: error)
                return false
            }
        }
        work = task
        return await task.value
    }

    public func stop() {
        work?.cancel()
        if isAsking { episodes.discussion(.library).stop() }
    }

    /// A new conversation. What was done stays among the operations.
    public func clear() {
        guard !isAsking else { return }
        (messages, numbers, problem) = ([], [], nil)
    }

    private struct Catalog: Sendable {
        let subjects: [Where.Subject]
        let byID: [String: Where.Subject]
        let states: [String: LocalLibrary.State]
        let feeds: Set<String>

        func hits(_ place: Where) -> [Where.Subject] { subjects.filter(place.matcher()) }
    }

    private func catalog() async throws -> Catalog {
        guard connection != nil else { throw AgentPlan.Wrong("本机资料库没有打开。") }
        let states = episodes.states, entries = try await library.all().filter { !$0.archived }
        let feeds = episodes.session?.subscriptions.map { $0.open() ? Set($0.feeds.map(\.title)) : [] } ?? []
        return await Task.detached {
            let subjects = entries.map { Where.Subject($0, states[$0.id]) }.sorted { ($0.day, $1.id) > ($1.day, $0.id) }
            return Catalog(subjects: subjects, byID: Dictionary(uniqueKeysWithValues: subjects.map { ($0.id, $0) }), states: states, feeds: feeds)
        }.value
    }

    private func number(_ id: String) -> Int {
        if let place = numbers.firstIndex(of: id) { return place + 1 }
        numbers.append(id)
        return numbers.count
    }

    private func article(_ number: JSONPart) throws -> String {
        guard let place = number.whole, numbers.indices.contains(place - 1) else { throw AgentPlan.Wrong("指令里的文章编号不对，没有采用。") }
        return numbers[place - 1]
    }

    private func answer(_ asked: String) async throws -> Message {
        let client = try episodes.chosen(), complete = episodes.ask(.organizer, client), catalog = try await catalog()
        // What was cut off once must not come back.
        await library.forgetAnswers(for: .organizer)
        var prompt = prompt(catalog), room = Self.mostData, reads = 0, questions = 0, isReminded = false, reply = AgentPlan.Reply()
        for round in 0...Self.rounds {
            let answer = try await complete(prompt, 4000, 180)
            questions += 1
            // One that cannot be read must not come back when the person asks again.
            await library.forgetAnswers(for: .organizer)
            try Task.checkCancellation()
            reply = try AgentPlan.read(answer)
            if reply.isPromise, !isReminded, round < Self.rounds {
                isReminded = true
                prompt += "\n\n===== 你刚才的回答 =====\n\(answer.short(2000))\n\n你说了要做，可是没有给指令，所以什么都不会发生。请重新回一个 JSON：要做就把指令写进 plans，要先看数据就用 tools，缺信息就在 reply 里问我。"
                continue
            }
            if reply.tools.isEmpty { break }
            guard round < Self.rounds else { throw AgentPlan.Wrong("查了\(Self.rounds)轮还没有结果。请说得具体一些。") }
            status = "正在查资料库…"
            var found = [String]()
            for (place, call) in reply.tools.prefix(Self.mostCalls).enumerated() {
                let name = call.fields?["name"]?.string ?? ""
                if name == "read_article" { reads += 1 }
                var whole = "一句话最多读\(Self.mostReads)次。"
                if name != "read_article" || reads <= Self.mostReads {
                    do { whole = try await look(name, call.fields?["args"], catalog) } catch let wrong as AgentPlan.Wrong { whole = "没有成功：" + wrong.words }
                }
                let text = whole.short(room)
                room -= text.count
                found.append("[\(place + 1)] \(name.short(40))\n\(text)" + (text.count < whole.count ? "\n（太多，后面没有给）" : ""))
            }
            prompt += "\n\n===== 查到的数据 =====\n\(found.joined(separator: "\n\n"))\n\n" + (round == Self.rounds - 1 ? "请回最终的 JSON，带 reply 和 plans，不能再查了。" : "请回最终的 JSON，或者再查一轮。")
            status = "正在想…"
        }
        if reply.isQuestion { return try await answered(asked, client, questions) }
        var cards = [Card](), direct = 0
        for raw in reply.plans {
            do {
                try Task.checkCancellation()
                var card = try await preview(try AgentPlan(raw, article: article), catalog)
                card.source = raw.line.short(600)
                // All of them together count, or a model could split many into small ones. A group only changes how the lists look.
                let count = switch card.plan { case .fold?, .unfold?: 0; default: card.preview?.count ?? 0 }
                card.isDirect = card.canRun && card.plan?.isDirect(direct + count) == true
                if card.isDirect { direct += count }
                cards.append(card)
            } catch let wrong as AgentPlan.Wrong { cards.append(Card(problem: wrong.words)) }
        }
        try Task.checkCancellation()
        if reply.dropped > 0 { cards.append(Card(problem: "还有\(reply.dropped)条超过了一次\(AgentPlan.most)条，没有采用。")) }
        if cards.isEmpty, Self.refuses(reply.words) {
            let reason = reply.words.dropFirst(reply.words.hasPrefix(Self.cannot) ? Self.cannot.count : 0).drop { "。， \n".contains($0) }
            note(reason.isEmpty ? reply.words : String(reason), asked: asked)
        }
        return Message(isMine: false, text: Self.plain(reply.words), cards: cards, model: client.choice.model, questions: questions)
    }

    /// The conversation about the library answers what the articles say, with its sources. The answer stays there too.
    private func answered(_ asked: String, _ client: ModelClient, _ questions: Int) async throws -> Message {
        let discussion = episodes.discussion(.library)
        status = "正在资料库里找答案…"
        let isAnswered = await discussion.ask(asked)
        try Task.checkCancellation()
        guard isAnswered, let turn = discussion.turns.last else { throw AgentPlan.Wrong(discussion.problem ?? "正在回答上一个问题，请稍后再问。") }
        return Message(isMine: false, text: turn.answer, turn: turn, model: client.choice.model, questions: questions + 2)
    }

    private func prompt(_ catalog: Catalog) -> String {
        func counted(_ all: [String], most: Int, _ more: (String) -> String = { _ in "" }) -> String {
            let counts = all.reduce(into: [String: Int]()) { if !$1.isEmpty { $0[$1, default: 0] += 1 } }
            return counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(most)
                .map { "\($0.key.replacing("\n", with: " ").short(60))（\(more($0.key))\($0.value)）" }.joined(separator: "、")
        }
        let tags = Topics.ranked(catalog.subjects.lazy.map(\.tags)), done = Dictionary(operations.map { ($0.id, $0.isUndone) }) { first, _ in first }
        var facts = OrganizerPrompt.Facts()
        facts.today = LibraryText.day(.now)
        facts.tags = tags.prefix(300).map { "\($0.name)（\($0.count)）" }.joined(separator: "、")
        facts.alike = Topics.alike(Array(tags.prefix(400)), apart: []).prefix(20).map { "\($0.one.name) / \($0.other.name)" }.joined(separator: "、")
        facts.sources = counted(catalog.subjects.map(\.source), most: 120) { catalog.feeds.contains($0) ? "订阅，" : "" }
        facts.domains = counted(catalog.subjects.map(\.host), most: 60)
        facts.rules = rules.map { "\($0.id)「\($0.name)」：\($0.place.words(catalog.hits($0.place).count))" }.joined(separator: "\n")
        facts.plans = messages.flatMap(\.cards).filter { $0.plan != nil }.suffix(16).map { card in
            (card.operation.map { done[$0] == true ? "[已撤销] " : "[已执行] " } ?? (card.isDismissed ? "[我不要这条] " : "[还没执行] ")) + card.source
        }.joined(separator: "\n")
        // A small model that reads its own refusal refuses again.
        var talk = messages.filter { $0.isMine || !Self.refuses($0.text) }.suffix(20).map { ($0.isMine ? "我：" : "你：") + $0.text.short($0.turn == nil ? 2000 : 500) }
        while talk.count > 1, talk.reduce(0, { $0 + $1.count }) > 8000 { talk.removeFirst() }
        facts.history = talk.joined(separator: "\n")
        return OrganizerPrompt.text(facts)
    }

    /// What the model may see before it answers. Nothing here changes anything.
    private func look(_ name: String, _ args: JSONPart?, _ catalog: Catalog) async throws -> String {
        let args = try args.map { value -> [String: JSONPart] in
            if value.isNothing { return [:] }
            guard let fields = value.fields else { throw AgentPlan.Wrong("args 要是一个对象。") }
            return fields
        } ?? [:]
        func meant() throws -> [Where.Subject] { catalog.hits(try AgentPlan.place(args["where"], mayBeEmpty: true, article: article)) }
        func one() throws -> Where.Subject {
            guard let number = args["article"] else { throw AgentPlan.Wrong("没有写是哪一篇。") }
            guard let subject = catalog.byID[try article(number)] else { throw AgentPlan.Wrong("这一篇已经不在了。") }
            return subject
        }
        switch name {
        case "count": return "\(try meant().count)篇"
        case "list_articles":
            let all = try meant()
            return (["共\(all.count)篇" + (all.count > Self.mostListed ? "，只列最近的\(Self.mostListed)篇" : "")] + all.prefix(Self.mostListed).map {
                "\(number($0.id)) | \($0.title.replacing("\n", with: " ").short(80)) | \(($0.source.isEmpty ? $0.category : $0.source).short(30)) | \($0.day) | \($0.tags.isEmpty ? "没有标签" : $0.tags.joined(separator: "、").short(80))"
            }).joined(separator: "\n")
        case "read_article":
            guard let text = try await library.rest(try one().id)?.text else { throw AgentPlan.Wrong("这一篇还没有正文。") }
            return try Self.part(of: text, args["heading"]?.string ?? "")
        case "read_note":
            let lines = catalog.states[try one().id]?.promptLines ?? ""
            return lines.isEmpty ? "没有读后感和划线。" : lines.short(3000)
        default: throw AgentPlan.Wrong("没有这个工具。")
        }
    }

    /// The short numbers are only between Spark and the model.
    nonisolated static func plain(_ words: String) -> String {
        words.replacing(/[（(]编号\s*#?\d+[）)]/, with: "").replacing(/编号\s*#?\d+(?:的)?(?:那篇|这篇|的文章)?/, with: "")
    }

    nonisolated static func part(of text: String, _ heading: String) throws -> String {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        func name(_ line: Substring) -> String { line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces) }
        let heads = lines.indices.filter { lines[$0].prefixMatch(of: /[#]{1,6}\s/) != nil }, wanted = name(heading.trimmingCharacters(in: .whitespacesAndNewlines)[...])
        guard !wanted.isEmpty else {
            let names = heads.prefix(40).map { name(lines[$0]).short(80) }.joined(separator: "；")
            return text.short(20_000).replacing(/!\[[^\[\]\n]{0,2000}\]\([^()\n]{0,4000}\)/, with: "").trimmingCharacters(in: .whitespacesAndNewlines).short(1500) + "\n\n小标题：" + (names.isEmpty ? "没有" : names)
        }
        guard let start = heads.first(where: { name(lines[$0]) == wanted }) else { throw AgentPlan.Wrong("没有叫这个名字的小标题。") }
        let part = lines[(start + 1)..<(heads.first { $0 > start } ?? lines.count)].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines).short(1500)
        return part.isEmpty ? "这一节是空的。" : part
    }

    // MARK: Previews

    private nonisolated static func row(_ one: Where.Subject, _ samples: [Sample] = []) -> Row {
        Row(id: one.id, title: one.title, about: [one.source.isEmpty ? one.category : one.source, one.day].filter { !$0.isEmpty }.joined(separator: "，"), samples: samples)
    }

    private nonisolated static func field(_ entry: LocalLibrary.Entry, _ field: AgentPlan.Field) -> String {
        switch field {
        case .title: entry.title
        case .author: entry.author ?? ""
        case .source: entry.source
        case .published: entry.published.map { LibraryText.day(Date(timeIntervalSince1970: Double($0))) } ?? ""
        }
    }

    /// A subscription names the source of its articles, and the next cable brings those of the Mac again.
    private nonisolated static func ownsSource(_ entry: LocalLibrary.Entry) -> Bool { entry.feed == nil && entry.origin != PhoneCopy.origin }

    private static func tooMany(_ count: Int) -> String? { count > AgentPlan.mostEdits ? "超过了一次\(AgentPlan.mostEdits)篇，请缩小范围。" : nil }

    private func address(_ wanted: String) throws -> String {
        guard let own = AgentPlan.address(wanted, in: messages.filter(\.isMine).map(\.text)), let url = FeedSource.address(own) else { throw AgentPlan.Wrong("网址要由你写在对话里，所以没有采用「\(wanted.short(80))」。") }
        return url.absoluteString
    }

    private func preview(_ plan: AgentPlan, _ catalog: Catalog) async throws -> Card {
        func card(_ title: String, _ words: String, _ all: [Where.Subject] = [], blocked: String? = nil, seen: Bool = false) -> Card {
            Card(preview: Preview(title: title, words: words, rows: all.map { Self.row($0) }, count: all.count, blocked: blocked), plan: plan, seen: seen ? Dictionary(uniqueKeysWithValues: all.map { ($0.id, 0) }) : [:])
        }
        switch plan {
        case .query(let place):
            let all = catalog.hits(place)
            var new = card("查找结果", place.words(all.count), all)
            new.preview?.isAnswer = true
            return new
        case .fold(let name, let place):
            let all = catalog.hits(place), same = rules.first { $0.place == place }
            return card("折叠成一组「\(name)」", place.words(all.count) + "。以后新来的也归进这一组。只改列表，不改文章。", all, blocked: same.map { "已经有条件相同的一组「\($0.name)」。" })
        case .unfold(let id):
            guard let rule = rules.first(where: { $0.id == id }) else { throw AgentPlan.Wrong("没有这条折叠规则，可能已经删掉了。") }
            let all = catalog.hits(rule.place)
            return card("不再折叠「\(rule.name)」", rule.place.words(all.count) + "会一篇一篇显示。", all)
        case .tag(let name, let isAdded, let place):
            let all = catalog.hits(place), rest = all.filter { $0.tags.contains(name) != isAdded }
            let wanted = isAdded ? rest.filter { $0.tags.count < ArticleTags.most } : rest
            return card((isAdded ? "加标签「" : "去掉标签「") + name + "」", place.words(all.count) + "。" + (rest.count < all.count ? "\(all.count - rest.count)篇已经是这样。" : "")
                + (wanted.count < rest.count ? "\(rest.count - wanted.count)篇的标签已满。" : ""), wanted, blocked: wanted.isEmpty ? "没有要改的文章。" : nil, seen: true)
        case .merge(let gone, let into):
            let all = catalog.subjects.filter { !Set(gone).isDisjoint(with: $0.tags) }, known = gone.filter { name in all.contains { $0.tags.contains(name) } }
            return card("合并标签", (known.isEmpty ? gone : known).map { "「\($0)」" }.joined(separator: "、") + "换成「\(into)」，共\(all.count)篇。", all, blocked: all.isEmpty ? "没有文章带这些标签。" : nil, seen: true)
        case .mark(let mark, let isOn, let place):
            let all = catalog.hits(place), wanted = all.filter { Self.has(mark, catalog.states[$0.id]) != isOn }
            return card(mark.words(isOn), place.words(all.count) + "。" + (wanted.count < all.count ? "\(all.count - wanted.count)篇已经是这样。" : ""), wanted, blocked: wanted.isEmpty ? "没有要改的文章。" : nil, seen: true)
        case .rename(let source, let name):
            let count = catalog.subjects.count { $0.source == source }
            return card("来源改名", "「\(source)」改成「\(name)」，共\(count)篇。",
                        blocked: !catalog.feeds.contains(source) ? "只能改订阅来源的名字，没有找到「\(source)」这个订阅。" : name == source ? "名字没有变化。" : catalog.feeds.contains(name) ? "已经有叫「\(name)」的订阅。" : nil)
        case .edit(let field, let value, let place):
            let entries = Dictionary(uniqueKeysWithValues: try await library.all().map { ($0.id, $0) })
            let all = catalog.hits(place).compactMap { one in entries[one.id].map { (one, $0) } }, free = field == .source ? all.filter { Self.ownsSource($0.1) } : all
            let wanted = free.filter { Self.field($0.1, field) != value }
            var new = card("改" + field.name, place.words(all.count) + "，\(field.name)改成「\(value)」。" + (free.count < all.count ? "\(all.count - free.count)篇来自订阅或 Mac，不改来源。" : ""),
                           blocked: wanted.isEmpty ? "没有要改的文章。" : field == .title && wanted.count > 1 ? "标题一次只能改一篇，这里有\(wanted.count)篇。" : Self.tooMany(wanted.count))
            new.preview?.rows = wanted.prefix(AgentPlan.mostEdits).map { one, entry in
                let old = Self.field(entry, field)
                return Self.row(one, [Sample(before: "", old: old.isEmpty ? "（空）" : old, new: value, after: "")])
            }
            new.preview?.count = wanted.count
            new.seen = Dictionary(uniqueKeysWithValues: wanted.map { ($0.0.id, $0.1.rev) })
            return new
        case .replace(let old, let text, let isExact, let place):
            var rows = [Row](), revs = [String: Int](), count = 0, marked = 0, isEmptied = false
            // Another summary writes the texts of episodes anew.
            for one in catalog.hits(place) where !["播客", "会议"].contains(one.category) {
                try Task.checkCancellation()
                guard let rest = try? await library.rest(one.id) else { continue }
                let places = await Task.detached { PlainWords.find(rest.text, old, isExact: isExact, most: AgentPlan.mostHits + 1) }.value
                guard !places.isEmpty else { continue }
                if text.allSatisfy(\.isWhitespace), PlainWords.replace(rest.text, places, with: text).allSatisfy(\.isWhitespace) { isEmptied = true }
                if catalog.states[one.id]?.marks.isEmpty == false { marked += 1 }
                (count, revs[one.id]) = (count + places.count, rest.rev)
                var row = Self.row(one, places.prefix(3).map { place in
                    let (before, old, after) = PlainWords.around(rest.text, place)
                    return Sample(before: before, old: old, new: text, after: after)
                })
                row.about += "，\(places.count)处"
                rows.append(row)
                if count > AgentPlan.mostHits || rows.count > AgentPlan.mostEdits { break }
            }
            var new = card("替换文字", "「\(old)」" + (text.isEmpty ? "删去" : "换成「\(text)」") + "，\(rows.count)篇里有\(count)处。链接、图片、代码和小结不改。" + (marked > 0 ? "其中\(marked)篇有划线，划过的文字改了以后，那处划线可能对不上。" : ""),
                           blocked: rows.isEmpty ? "没有找到这段文字。" : isEmptied ? "这样会有文章没有正文，所以没有采用。" : count > AgentPlan.mostHits ? "超过了一次\(AgentPlan.mostHits)处，请缩小范围。" : Self.tooMany(rows.count))
            new.preview?.count = rows.count
            new.preview?.rows = rows
            new.seen = revs
            return new
        case .note(let id, let text):
            guard let one = catalog.byID[id] else { throw AgentPlan.Wrong("这一篇已经不在了。") }
            let earlier = catalog.states[id]?.reflection ?? ""
            var new = card(text.isEmpty ? "清除读后感" : "写读后感", earlier.isEmpty || text.isEmpty ? "写在这一篇后面：" : "会换掉原来的读后感。", [one], blocked: earlier == text ? "没有变化。" : nil)
            if text.isEmpty { new.preview = Preview(title: "清除读后感", words: "清除这一篇的读后感。", rows: [Self.row(one)], count: 1, blocked: new.preview?.blocked) }
            new.preview?.note = text
            new.preview?.earlier = earlier
            return new
        case .collect(let wanted):
            let address = try address(wanted), known = try await library.title(from: address)
            var new = card("收录网址", address + "\n收进「剪藏」，再读取网页正文。", blocked: known.map { "资料库里已经有《\($0)》。" })
            new.plan = .collect(address)
            new.preview?.button = "收录"
            return new
        case .subscribe(let wanted, let title, let kind, let group):
            let address = try address(wanted)
            guard let subscriptions = episodes.session?.subscriptions else { throw AgentPlan.Wrong("本机资料库没有打开。") }
            status = "正在看这个来源…"
            let offer: Subscriptions.Offer
            do { offer = try await subscriptions.look(address) } catch { try Task.checkCancellation(); throw AgentPlan.Wrong("没有订阅\(address)：" + Subscriptions.message(error)) }
            let name = title.isEmpty ? offer.title : title, kind = kind.isEmpty ? offer.kind : kind
            var new = card("订阅「\(name)」", "\(address)\n归在「\(kind)」" + (group.isEmpty ? "" : "，分组「\(group)」") + "，先收最近\(Self.first)篇，以后按订阅设置检查更新。")
            (new.plan, new.offer) = (.subscribe(address, title: name, kind: kind, group: group), offer)
            new.preview?.rows = offer.recent.enumerated().map { Row(id: String($0.offset), title: $0.element, about: "", isArticle: false) }
            new.preview?.button = "订阅"
            return new
        case .summarize(let place):
            let all = catalog.hits(place), found = await episodes.plan(all.prefix(Self.mostSearched).map(\.id)), articles = Array(found.articles.prefix(AgentPlan.mostSummaries))
            let rest = found.articles.count - articles.count
            var words = place.words(all.count) + "。"
            if !articles.isEmpty { words += "给其中\(articles.count)篇写小结" + (rest > 0 ? "（一次最多\(AgentPlan.mostSummaries)篇，还剩\(rest)篇）" : "") + "，播客和会议还有整理稿。文字会一篇一篇发给\(model)，可能产生费用。" }
            if !found.skipped.isEmpty { words += "跳过：\(found.skipped)。" }
            if all.count > Self.mostSearched { words += "只看了最近的\(Self.mostSearched)篇。" }
            let known = Set(articles.map(\.id))
            // A large batch is not done on this device, also not when the assistant is asked for it.
            let device = episodes.session?.batchDevice ?? .phone
            let large = BatchLimit.isLarge(articles.count, on: device) ? "一次超过\(BatchLimit.own(device))篇，这台设备不自己做。请在书架里选中这些文章，交给电脑处理。" : nil
            var new = card("整理\(articles.count)篇", words, all.filter { known.contains($0.id) }, blocked: articles.isEmpty ? "没有可以整理的文章。" : large)
            new.articles = articles
            new.preview?.button = "开始"
            return new
        case .review(let kind, let days, let months, let topic, let place):
            let picked = place.map(catalog.hits) ?? []
            let review = Review(kind, days: days, topic: topic, months: months, articles: picked.prefix(ReviewPrompt.maxPicked + 1).map(\.id)), outlook = await episodes.outlook(review)
            var new = card(ModelClient.tidy(review.title), "会用到\(kind == .topic ? "其中相关的几十篇，先查" : "")\(outlook.articles)篇，发给\(model)，最多问\(outlook.questions)次，可能产生费用。用到的划线、笔记和读后感也会发过去。写好后放进「报告」。",
                           kind == .picked ? picked : [], blocked: outlook.problem)
            new.preview?.button = "开始写"
            return new
        }
    }

    /// The most recent articles that a new subscription brings, as its page offers.
    private static let first = 5
    private var model: String { assistant.choice.map { ModelChoice.short($0.model) } ?? "模型" }

    private nonisolated static func has(_ mark: AgentPlan.Mark, _ state: LocalLibrary.State?) -> Bool {
        switch mark {
        case .starred: state?.starred == true
        case .later: state?.later == true
        case .read: state?.read == true
        }
    }

    // MARK: Doing it

    private func change(_ id: UUID, _ edit: (inout Card) -> Void) {
        for place in messages.indices { if let card = messages[place].cards.firstIndex(where: { $0.id == id }) { return edit(&messages[place].cards[card]) } }
    }

    public func dismiss(_ id: UUID, _ on: Bool = true) { change(id) { if !$0.isRunning, $0.operation == nil { $0.isDismissed = on } } }

    private func inTurn(_ work: @escaping @MainActor () async -> Void) {
        let before = last
        last = Task {
            await before?.value
            await work()
        }
    }

    /// Waits for everything that was started.
    func settled() async { while let now = last { await now.value; if last == now { return } } }

    /// Does what the card says, with the articles that the person saw on it.
    public func run(_ id: UUID) {
        guard let message = messages.first(where: { $0.cards.contains { $0.id == id } }), let card = message.cards.first(where: { $0.id == id }), card.canRun, let plan = card.plan, let preview = card.preview else { return }
        change(id) { ($0.isRunning, $0.problem) = (true, nil) }
        inTurn { [self] in
            // A card before this one may have changed the same articles, which this one still means.
            let card = messages.lazy.flatMap(\.cards).first { $0.id == id } ?? card
            let base = Operation(id: UUID(), at: .now, title: preview.title, about: preview.words.short(300), model: message.model, questions: message.questions)
            do {
                try await perform(plan, card, base)
                change(id) { ($0.isRunning, $0.operation) = (false, base.id) }
            } catch {
                // It may have been written down before it failed.
                if operations.contains(where: { $0.id == base.id }) { _ = keep(operations.filter { $0.id != base.id }) }
                change(id) { ($0.isRunning, $0.isDirect, $0.problem) = (false, false, Episodes.words(for: error)) }
            }
        }
    }

    private func begin(_ base: Operation, _ edit: (inout Operation) -> Void) throws {
        var new = base
        edit(&new)
        guard keep([new] + operations) else { throw AgentPlan.Wrong("没有存下撤销记录，所以没有改动。请检查剩余空间。") }
    }

    private func end(_ base: Operation, _ edit: (inout Operation) -> Void) {
        var all = operations
        guard let place = all.firstIndex(where: { $0.id == base.id }) else { return }
        edit(&all[place])
        // What was done is on the list also when there is no more room for its last words.
        if !keep(all) { operations = all }
    }

    private func key(_ id: String) -> ShelfItem.Key { .init(kind: .doc, id: id) }

    private func perform(_ plan: AgentPlan, _ card: Card, _ base: Operation) async throws {
        guard let connection else { throw AgentPlan.Wrong("本机资料库没有打开。") }
        let disk = AgentPlan.Wrong("没有存下，请检查剩余空间。")
        switch plan {
        case .query: throw AgentPlan.Wrong("这一条只是查找。")
        case .fold(let name, let place):
            if let same = rules.first(where: { $0.place == place }) { throw AgentPlan.Wrong("已经有条件相同的一组「\(same.name)」。") }
            guard rules.count < FoldedSources.mostRules else { throw AgentPlan.Wrong("最多\(FoldedSources.mostRules)条折叠规则。") }
            let rule = FoldRule(id: String(UUID().uuidString.lowercased().prefix(8)), name: name, place: place)
            try begin(base) { ($0.fold, $0.result) = (rule, "已折叠成一组") }
            guard connection.folded.add(rule) else { throw disk }
            await connection.countFolded()
        case .unfold(let id):
            guard let place = rules.firstIndex(where: { $0.id == id }) else { throw AgentPlan.Wrong("这条折叠规则已经删掉了。") }
            try begin(base) { ($0.fold, $0.place, $0.result) = (rules[place], place, "已不再折叠") }
            guard connection.folded.remove(rule: id) else { throw disk }
        case .tag(let name, let isAdded, _): try await tag(connection, card.seen.keys, base) { isAdded ? $0 + [name] : $0.filter { $0 != name } }
        case .merge(let gone, let into): try await tag(connection, card.seen.keys, base) { $0.map { gone.contains($0) ? into : $0 } }
        case .mark(let mark, let isOn, _):
            let states = episodes.states, wanted = try await here(card.seen.keys).filter { Self.has(mark, states[$0]) != isOn }
            guard !wanted.isEmpty else { throw AgentPlan.Wrong("没有要改的文章。") }
            try begin(base) { ($0.marked, $0.mark, $0.isOn, $0.result) = (wanted, mark, isOn, "改了\(wanted.count)篇") }
            set(connection, mark, isOn, wanted)
        case .rename(let source, let name):
            let feeds = try feeds().filter { $0.title == source }
            guard !feeds.isEmpty else { throw AgentPlan.Wrong("没有找到「\(source)」这个订阅。") }
            try begin(base) { ($0.feeds, $0.name, $0.result) = (Dictionary(uniqueKeysWithValues: feeds.map { ($0.id, $0.title) }), name, "已改名") }
            guard await rename(Dictionary(uniqueKeysWithValues: feeds.map { ($0.id, name) })) > 0 else { throw AgentPlan.Wrong("没有改成，请再试一次。") }
        case .edit(let field, let value, _):
            var changes = [Change]()
            for (id, rev) in card.seen.sorted(by: { $0.key < $1.key }) {
                if let entry = try await library.entry(id), entry.rev == rev, !entry.archived { changes.append(Change(entry: entry, field: field, old: Self.field(entry, field), new: value)) }
            }
            try await edit(connection, changes, of: card.seen.count, base)
        case .replace(let old, let new, let isExact, _):
            var changes = [Change]()
            for (id, rev) in card.seen.sorted(by: { $0.key < $1.key }) {
                guard let entry = try await library.entry(id), entry.rev == rev, !entry.archived, let rest = try await library.rest(id), rest.rev == rev else { continue }
                let text = await Task.detached { PlainWords.replace(rest.text, PlainWords.find(rest.text, old, isExact: isExact, most: AgentPlan.mostHits), with: new) }.value
                changes.append(Change(entry: entry, field: nil, old: rest.text, new: text))
            }
            try await edit(connection, changes, of: card.seen.count, base)
        case .note(let id, let text):
            guard try await library.entry(id)?.archived == false else { throw AgentPlan.Wrong("这一篇已经不在了。") }
            let record = connection.store.record(key(id))
            // Something may have been written since the card was shown.
            guard record.reflection == card.preview?.earlier else { throw AgentPlan.Wrong("这篇的读后感刚刚改过，没有动它。请再说一次。") }
            try begin(base) { ($0.article, $0.note, $0.earlier, $0.origin, $0.result) = (id, text, record.reflection, record.reflectionOrigin, text.isEmpty ? "已清除" : "已写下") }
            guard reflect(connection, id, text, record.reflectionOrigin) else { throw disk }
        case .collect(let address):
            if let known = try await library.title(from: address) { throw AgentPlan.Wrong("资料库里已经有《\(known)》。") }
            let item = InboxItem(title: DefaultTitle.link(address) ?? address, address: address), id = item.id.uuidString.lowercased()
            try begin(base) { ($0.made, $0.result) = (id, "已收录") }
            try await library.collect(item, files: [])
            await connection.refreshLists()
            if let clipper = connection.clipper { Task { await clipper.run() } }
        case .subscribe(let address, let title, let kind, let group):
            guard let subscriptions = episodes.session?.subscriptions, let offer = card.offer else { throw AgentPlan.Wrong("请再说一次。") }
            try begin(base) { ($0.subscribed, $0.name, $0.result) = (address, title, "已订阅") }
            guard await subscriptions.add(offer, title: title, kind: kind, group: group, start: Self.first) else { throw AgentPlan.Wrong(subscriptions.problem ?? "没有订阅成，可能已经订阅过。") }
        case .summarize:
            try begin(base) { ($0.jobs, $0.result) = ([:], "没有开始") }
            await episodes.start(card.articles)
            let jobs = Dictionary(uniqueKeysWithValues: card.articles.compactMap { one in episodes.job(one.id).flatMap { $0.isOpen ? (one.id, $0.wish) : nil } })
            guard !jobs.isEmpty else { throw AgentPlan.Wrong("没有要整理的文章，可能已经整理过。") }
            end(base) { ($0.jobs, $0.result) = (jobs, "已开始整理\(jobs.count)篇") }
        case .review(let kind, let days, let months, let topic, let place):
            let id = Review.newID, articles = place == nil ? [] : card.preview?.rows.map(\.id) ?? []
            try begin(base) { ($0.made, $0.isReport, $0.result) = (id, true, "已开始写") }
            guard episodes.start(Review(kind, days: days, topic: topic, months: months, articles: articles), as: id) else { throw AgentPlan.Wrong("同样的复盘已经在写了。") }
        }
    }

    /// Those that still are in the library.
    private func here(_ ids: some Sequence<String>) async throws -> [String] {
        let there = Set(try await library.all().filter { !$0.archived }.map(\.id))
        return ids.filter(there.contains).sorted()
    }

    private func set(_ connection: Connection, _ mark: AgentPlan.Mark, _ on: Bool, _ ids: [String]) {
        connection.set(mark.flag, on, of: ids.map { ShelfItem(kind: .doc, id: $0, title: "", rev: 0, updated: 0) })
    }

    private func tag(_ connection: Connection, _ ids: some Sequence<String>, _ base: Operation, _ change: ([String]) -> [String]) async throws {
        var changes = [String: Tags]()
        for id in try await here(ids) {
            let old = connection.store.record(key(id)).tags, new = ArticleTags.cleaned(change(old))
            if new != old { changes[id] = Tags(added: new.filter { !old.contains($0) }, gone: old.filter { !new.contains($0) }) }
        }
        guard !changes.isEmpty else { throw AgentPlan.Wrong("没有要改的文章。") }
        try begin(base) { ($0.tags, $0.result) = (changes, "改了\(changes.count)篇") }
        connection.retag(changes.keys.map(key), change)
    }

    private func reflect(_ connection: Connection, _ id: String, _ text: String, _ origin: String?) -> Bool {
        connection.store.change(key(id)) {
            $0.reflection = text
            $0.reflectionOrigin = SparkText.hasVisibleText(text) ? origin : nil
        }
    }

    private func feeds() throws -> [Feed] {
        guard let subscriptions = episodes.session?.subscriptions, subscriptions.open() else { throw AgentPlan.Wrong("订阅暂时读不出来，请稍后再试。") }
        return subscriptions.feeds
    }

    /// How many have the new name now.
    private func rename(_ names: [UUID: String]) async -> Int {
        guard let subscriptions = episodes.session?.subscriptions else { return 0 }
        for (id, name) in names { if let feed = subscriptions.feeds.first(where: { $0.id == id }) { await subscriptions.change(id, title: name, kind: feed.kind, group: feed.group, skipsShorts: feed.leavesShorts) } }
        return subscriptions.feeds.count { names[$0.id] == $0.title }
    }

    private struct Change {
        let entry: LocalLibrary.Entry
        /// Nil for the text below the summary.
        let field: AgentPlan.Field?
        let old, new: String
    }

    private static func mark(_ text: String) -> String { SparkTransport.fingerprint(Data(text.utf8)) }

    private func edit(_ connection: Connection, _ changes: [Change], of seen: Int, _ base: Operation) async throws {
        guard !changes.isEmpty else { throw AgentPlan.Wrong("这些文章刚刚改过，没有动它们。请再说一次。") }
        let earlier = changes.map { Earlier(id: $0.entry.id, field: $0.field, old: $0.old, made: Self.mark($0.new), at: $0.field == .published ? $0.entry.published : nil) }
        guard read(), let data = try? JSONEncoder().encode(earlier), (try? put(data, base.id.uuidString + ".texts")) != nil else { throw AgentPlan.Wrong("没有存下撤销记录，所以没有改动。请检查剩余空间。") }
        try begin(base) { ($0.hasTexts, $0.result) = (true, "改到一半时中断") }
        var count = 0, problem: String?
        for change in changes {
            do { if try await put(change.entry.id, over: change.entry.rev, change.field, change.new) { count += 1 } } catch {
                problem = Episodes.words(for: error)
                break
            }
        }
        await connection.refreshLists()
        guard count > 0 else { throw AgentPlan.Wrong(problem ?? "这些文章刚刚改过，没有动它们。请再说一次。") }
        end(base) { $0.result = "改了\(count)篇" + (problem.map { "，其余没有改：" + $0 } ?? (count < seen ? "，\(seen - count)篇刚刚改过，没有动" : "")) }
    }

    /// False for an article that is another one than `rev` by now. The lists are still to be read again.
    private func put(_ id: String, over rev: Int, _ field: AgentPlan.Field?, _ value: String, at: Int? = nil) async throws -> Bool {
        let new = try await library.amend(id, over: rev, text: field == nil ? value : nil) { entry in
            switch field {
            case nil: break
            case .title: entry.title = value
            case .author: entry.author = value.isEmpty ? nil : value
            case .source: entry.source = value
            case .published: entry.published = at ?? AgentPlan.moment(value)
            }
        }
        guard let new else { return false }
        // The person agreed to this change too, so another card about the same article still holds.
        for message in messages.indices { for card in messages[message].cards.indices where messages[message].cards[card].seen[id] == rev { messages[message].cards[card].seen[id] = new } }
        if let connection, let title = try await library.entry(id)?.title {
            connection.rename(key(id), title, new)
            await connection.pages[key(id)]?.open()
        }
        return true
    }

    // MARK: Taking it back

    public func undo(_ id: UUID) {
        guard let operation = operations.first(where: { $0.id == id }), !operation.isUndone, undoing.insert(id).inserted else { return }
        inTurn { [self] in
            defer { undoing.remove(id) }
            do {
                let remark = try await revert(operation)
                end(operation) { ($0.isUndone, $0.remark) = (true, remark) }
            } catch { end(operation) { $0.remark = Episodes.words(for: error) } }
        }
    }

    /// Only what the operation did goes back. What the person changed since stays. Returns what is worth knowing.
    private func revert(_ operation: Operation) async throws -> String {
        guard let connection else { throw AgentPlan.Wrong("本机资料库没有打开。") }
        if let rule = operation.fold {
            guard operation.place.map({ connection.folded.add(rule, at: $0) }) ?? connection.folded.remove(rule: rule.id) else { throw AgentPlan.Wrong("没有存下，请检查剩余空间。") }
            await connection.countFolded()
        }
        for (id, tags) in operation.tags ?? [:] {
            // What was deleted for good must not leave its tags behind again.
            guard try await library.entry(id) != nil else { continue }
            connection.retag([key(id)]) { now in now.filter { !tags.added.contains($0) } + tags.gone.filter { !now.contains($0) } }
        }
        if let ids = operation.marked, let mark = operation.mark, let isOn = operation.isOn {
            let states = episodes.states
            var same = [String]()
            for id in ids where Self.has(mark, states[id]) == isOn { if try await library.entry(id) != nil { same.append(id) } }
            guard !same.isEmpty else { throw AgentPlan.Wrong("这些文章后来又改过，没有动。") }
            set(connection, mark, !isOn, same)
            if same.count < ids.count { return "\(ids.count - same.count)篇后来又改过，没有动。" }
        }
        if let names = operation.feeds, let name = operation.name {
            let feeds = try feeds(), same = names.filter { id, _ in feeds.contains { $0.id == id && $0.title == name } }
            guard !same.isEmpty else { throw AgentPlan.Wrong("来源已经不叫「\(name)」，没有动。") }
            guard await rename(same) > 0 else { throw AgentPlan.Wrong("没有改成，请再试一次。") }
        }
        if let id = operation.article {
            guard connection.store.record(key(id)).reflection == operation.note else { throw AgentPlan.Wrong("读后感后来又改过，没有动。") }
            guard reflect(connection, id, operation.earlier ?? "", operation.origin) else { throw AgentPlan.Wrong("没有存下，请检查剩余空间。") }
        }
        if let address = operation.subscribed {
            guard let feed = try feeds().first(where: { $0.address == address }), let subscriptions = episodes.session?.subscriptions else { throw AgentPlan.Wrong("这个订阅已经不在了。") }
            subscriptions.remove(feed.id)
            guard !subscriptions.feeds.contains(where: { $0.id == feed.id }) else { throw AgentPlan.Wrong(subscriptions.problem ?? "没有退订成功，请再试一次。") }
            return "已经收下的文章留在资料库里。"
        }
        if let jobs = operation.jobs {
            let open = jobs.filter { id, wish in episodes.job(id).map { $0.wish == wish && $0.isOpen } == true }.keys
            guard !open.isEmpty else { throw AgentPlan.Wrong("已经整理完了，没有可以停下的。小结留在文章里。") }
            open.forEach(episodes.remove)
            return open.count < jobs.count ? "停下了\(open.count)篇，已经整理好的留着。" : ""
        }
        if let id = operation.made {
            if operation.isReport == true, let job = episodes.job(id), job.state != .done {
                episodes.remove(id)
                return ""
            }
            guard let entry = try await library.entry(id), !entry.archived else { throw AgentPlan.Wrong("这篇已经不在资料库里。") }
            if let problem = await connection.setArchived(true, id: id, rev: entry.rev) { throw AgentPlan.Wrong(problem) }
            return "已移到废纸篓。"
        }
        guard operation.hasTexts == true else { return "" }
        guard let data = try? Data(contentsOf: folder.appending(path: operation.id.uuidString + ".texts")), let earlier = try? JSONDecoder().decode([Earlier].self, from: data) else { throw AgentPlan.Wrong("撤销记录读不出来。") }
        var left = 0
        for old in earlier {
            var there: (rev: Int, text: String)?
            if let field = old.field { there = try await library.entry(old.id).flatMap { $0.archived ? nil : ($0.rev, Self.field($0, field)) } } else { there = try await library.rest(old.id).map { ($0.rev, $0.text) } }
            // The change never reached it, or an earlier attempt took it back already.
            if there?.text == old.old { continue }
            guard let there, Self.mark(there.text) == old.made, try await put(old.id, over: there.rev, old.field, old.old, at: old.at) else { left += 1; continue }
        }
        await connection.refreshLists()
        if left == earlier.count { throw AgentPlan.Wrong(left == 1 ? "这篇后来又改过，没有动。" : "这\(left)篇后来又改过，没有动。") }
        return left > 0 ? "\(left)篇后来又改过，没有动。" : ""
    }

    // MARK: What came of it

    /// How far the work is that an operation began, in words. Nil when there is none.
    public func progress(of operation: Operation) -> String? {
        guard !operation.isUndone else { return nil }
        if operation.isReport == true, let id = operation.made { return episodes.job(id)?.words }
        guard let jobs = operation.jobs, !jobs.isEmpty else { return nil }
        let mine = jobs.compactMap { id, wish in episodes.job(id).flatMap { $0.wish == wish ? $0 : nil } }, open = mine.count(where: \.isOpen), failed = mine.count { $0.state == .failed }
        return open > 0 ? "还有\(open)篇在排队或整理" : failed > 0 ? "\(failed)篇没有做成，可以在「我的」的「整理任务」里重试" : "都整理完了"
    }

    /// The article that an operation made, once there is one to open.
    public func page(of operation: Operation) -> ReaderPage? {
        guard !operation.isUndone, let id = operation.made, operation.isReport != true || episodes.job(id)?.hasPage != false else { return nil }
        return page(id, title: operation.isReport == true ? episodes.job(id)?.title ?? "" : "")
    }

    public func page(_ id: String, title: String) -> ReaderPage? { connection?.page(kind: .doc, id: id, title: title, updated: 0) }
}
