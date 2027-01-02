import Foundation
import os
import Observation
import SparkCore

/// Writes summaries on this phone, one after the other: the words of an episode first, then what the chosen model makes of them.
/// The list lies in a file, and every answer of the model is kept until its article is done, so an interruption costs nothing.
@MainActor @Observable public final class Episodes {
    public internal(set) var study: StudyRun?
    public struct Job: Codable, Sendable, Equatable, Identifiable {
        public enum State: String, Codable, Sendable { case waiting, running, failed, done }

        /// What is done. Nil for the summary and the edited text of an article.
        public enum Work: Codable, Sendable, Equatable {
            case translation
            /// The job has the name of the report that it writes.
            case review(Review)
            /// The brief of the day, about what came in since then.
            case brief(since: Date)
        }

        /// The article.
        public let id: String
        public internal(set) var work: Work?
        /// The same article may be started again before the earlier work has ended.
        var wish = UUID()
        public internal(set) var title: String
        public internal(set) var state = State.waiting
        /// The step it is at, why it failed, or what came of it.
        public internal(set) var words = Job.queued
        static let queued = "排队中"
        /// The person allowed to load the audio of this one, and said what language to listen for.
        var listens: String?
        public internal(set) var isAutomatic = false
        /// It failed because there was nothing to read.
        public internal(set) var isWordless = false
        /// How often the connection broke off since the model last answered. Each of these questions may have been paid for.
        var broken: Int?
        /// How often work on it began since it last got any further. It stays when Spark is ended in the middle.
        var begun: Int?
        /// How many questions it asked the model since the person wanted it. An interruption gives it no new ones.
        var paid: Int?
        var approval: Approval?
        var requiresReview: Bool?
        public var needsConfirmation: Bool { requiresReview == true }
        /// It has its place among the automatic work of a day.
        var isCounted: Bool?
        /// The text is there, but not its translation.
        var lacksTranslation: Bool?
        /// When something that may pass kept Spark from the words of a new episode for the first time.
        var delayed: Date?
        public internal(set) var changed = Date.now
        /// Its captions have to come from YouTube, which refuses for now.
        var youtube: Bool?
        public var awaitsYouTube: Bool { youtube == true && state == .waiting }

        public var isReview: Bool { if case .review = work { true } else { false } }
        public var isBrief: Bool { if case .brief = work { true } else { false } }
        /// It makes an article of its own.
        var makes: Bool { isReview || isBrief }
        /// Whether there is an article to open. A report is there once it is written.
        public var hasPage: Bool { !makes || state == .done }
        var desk: LocalLibrary.Desk { makes ? .report(id) : .article(id) }
        public var isOpen: Bool { state == .waiting || state == .running }
    }

    /// What can be done with an open article.
    public struct Offer: Sendable, Equatable {
        public enum Kind: Sendable, Equatable {
            /// There are captions, a text of the publisher, or words that were heard before.
            case episode
            /// Only the audio is there. It is loaded when the person wants that.
            case audio
            case article
        }
        public let kind: Kind
        /// Nil until there is a summary.
        public let writer: String?
        public let hasWords: Bool
        /// Whether there is audio to listen to when there are no captions.
        public let hasAudio: Bool
        public let seconds: Int
        /// What the episode is probably spoken in.
        public let language: String
        /// A paper gets a guide through its sections.
        public let isPaper: Bool
        /// Whether a summary makes sense. A short text and a report need none.
        public let canSum: Bool
        /// Most of the text is in another language and has no translation yet.
        public var canTranslate: Bool { untranslated > 0 }
        /// So many paragraphs have no translation.
        public let untranslated: Int
    }

    public private(set) var jobs = [Job]()
    /// The article was deleted, or lies in the trash.
    struct Gone: Error {}

    private struct Saved: Codable {
        var jobs: [Job]
        var halt: String?
        /// Articles that left the list while a part of their translation was missing.
        var lacking: Set<String>?
        /// When the automatic work of the last day began.
        var spent: [Date]?
        /// When the last brief was put on the list.
        var briefed: Date?
        /// From where the one that is not written yet looks back.
        var owed: Date?
        var youtube: YouTubePause?
    }
    /// YouTube refused, and what needs it waits together.
    public private(set) var youtube: YouTubePause?
    public var isHeldByYouTube: Bool { youtube != nil && jobs.contains(where: \.awaitsYouTube) }
    /// One try before the pause is over, because the network is another one.
    @ObservationIgnored private var early = false
    /// Tries again when the pause is over, while Spark is running.
    @ObservationIgnored private var alarm: Task<Void, Never>?
    @ObservationIgnored private var lacking = Set<String>()
    @ObservationIgnored private var spent = [Date]()
    @ObservationIgnored var briefed: Date?
    @ObservationIgnored var owed: Date?
    /// The longest episode needs fewer questions. A text can be made so that every answer leaves something open.
    nonisolated static let mostQuestions = 400
    /// A source may bring any number of episodes, and each of them costs money.
    static let mostAutomatic = 30
    private static let fullDay = "一天内已经自动整理了\(mostAutomatic)篇，先停下了，免得多花钱。"
    /// The automatic work of a day is done. The person's own wishes go on as ever.
    // The words are saved with the jobs. Versions before 2026-12-26 wrote them with a space around the number.
    public var isFull: Bool { halt?.replacing(" ", with: "") == Self.fullDay }

    /// Articles that a screen asked about.
    public private(set) var offers = [String: Offer]()
    /// Why the rest waits: three in a row failed, which is hardly the fault of the episodes.
    public private(set) var halt: String?
    public let assistant: Assistant

    @ObservationIgnored var discussions = [Discussion.Subject: Discussion]()
    /// Gets things done at a word of the person.
    @ObservationIgnored public private(set) lazy var organizer = Organizer(self)
    @ObservationIgnored weak var session: MobileSession?
    @ObservationIgnored let library: LocalLibrary
    @ObservationIgnored private let load: Subscriptions.Load
    @ObservationIgnored private let hear: Listener.Hear
    @ObservationIgnored private let file: URL
    @ObservationIgnored var billingIdentity: (digest: String, id: UUID)?
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var work: Task<Void, Never>?
    /// Somebody wanted to go on while the work was still ending.
    @ObservationIgnored private var again = false
    /// The system ends apps that nobody looks at, and so does the person. That says nothing about the article.
    @ObservationIgnored private var isAway = false
    /// The person wants something done although the automatic work has stopped.
    @ObservationIgnored private var wished = false
    @ObservationIgnored private var current: Task<String, any Error>?

    init(library: LocalLibrary, assistant: Assistant, load: @escaping Subscriptions.Load, hear: @escaping Listener.Hear) {
        (self.library, self.assistant, self.load, self.hear) = (library, assistant, load, hear)
        file = library.root.appending(path: "jobs.json")
        assistant.automaticEnded = { [weak self] in self?.dropAutomatic() }
        assistant.briefsEnded = { [weak self] in self?.dropBrief() }
    }

    public var running: Job? { jobs.first { $0.state == .running } }
    public var open: [Job] { jobs.filter(\.isOpen) }
    public var isWorking: Bool { running != nil }
    /// So many questions wait for an answer. A phone that locks itself meanwhile breaks the connection.
    var asking = 0
    public var isAwaited: Bool { isWorking || asking > 0 }
    public func job(_ id: String) -> Job? { jobs.first { $0.id == id } }

    // MARK: The list

    /// False while the phone is locked, so that an unread list is never written over.
    @discardableResult private func read() -> Bool {
        guard !loaded else { return true }
        do {
            let data = try Data(contentsOf: file)
            if let saved = try? JSONDecoder().decode(Saved.self, from: data) { (jobs, halt, lacking, spent, briefed, owed, youtube) = (saved.jobs, saved.halt, saved.lacking ?? [], saved.spent ?? [], saved.briefed, saved.owed, saved.youtube) }
        } catch CocoaError.fileReadNoSuchFile {} catch { return false }
        for index in jobs.indices where jobs[index].state == .running {
            // Otherwise a file that ends the app would end it again at every start.
            if jobs[index].begun ?? 0 >= 3 { (jobs[index].state, jobs[index].words, jobs[index].begun) = (.failed, "做这一篇时 Spark 连续3次意外关闭，先不再试。", nil) } else {
                (jobs[index].state, jobs[index].words) = (.waiting, "上次被打断，接着做")
            }
        }
        loaded = true
        setAlarm()
        if !assistant.isAutomatic { dropAutomatic() }
        // The app may have ended before a report that was stopped was thrown away.
        library.forgetReports(but: Set(jobs.filter(\.makes).map(\.id)))
        return true
    }

    func loadList() -> Bool { read() }

    /// After something was put on the list.
    func begin() {
        wish()
        beginQuietly()
    }

    func beginQuietly() {
        write()
        resume()
    }

    func rename(_ id: String, _ title: String) { change(id, keeps: false) { $0.title = title } }

    @discardableResult private func write() -> Bool {
        guard loaded else { return false }
        // Confirmed requests must be recorded durably before they can leave the device.
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        do {
            try JSONEncoder().encode(Saved(jobs: jobs, halt: halt, lacking: lacking.isEmpty ? nil : lacking, spent: spent.isEmpty ? nil : spent, briefed: briefed, owed: owed, youtube: youtube)).write(to: file, options: LocalLibrary.workOptions)
            return true
        } catch { return false }
    }

    func recordRequest(_ job: Job) -> Bool {
        guard let current = self.job(job.id), current.wish == job.wish,
              let approval = current.approval, (current.paid ?? 0) < approval.requests else { return false }
        change(job.id, keeps: false) { $0.paid = ($0.paid ?? 0) + 1 }
        return write()
    }

    private func change(_ id: String, keeps: Bool = true, _ change: (inout Job) -> Void) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        change(&jobs[index])
        jobs[index].changed = .now
        if keeps { write() }
    }

    // MARK: Wishes

    /// Tells the open article what can be done with it.
    public func look(_ id: String) async {
        read()
        guard let material = try? await library.material(id), !material.isWaiting, let kind = Self.kind(of: material) else { return offers[id] = nil }
        offers[id] = await Task.detached {
            Offer(kind: kind, writer: material.writer, hasWords: material.hasWords, hasAudio: material.audio != nil, seconds: material.seconds,
                  language: Transcript.language(of: material.title + "\n" + material.text), isPaper: material.isPaper, canSum: material.isWorkable, untranslated: Self.untranslated(material))
        }.value
    }

    /// Spark 1.0 leaves out what is hardly longer than a title.
    private nonisolated static func untranslated(_ material: LocalLibrary.Material) -> Int {
        !material.isEpisode && material.text.count >= 200 && !Transcript.language(of: material.text).hasPrefix("zh") ? ArticleTranslation.missing(material.text) : 0
    }

    public func translate(_ id: String, title: String) {
        guard read(), job(id)?.isOpen != true else { return }
        add(id, title: title, work: .translation)
        begin()
    }

    /// Puts an article on the list. `listens` names the language when the person wants its audio written down.
    public func start(_ id: String, title: String, listens: String? = nil) {
        guard read() else { return }
        if let open = job(id), open.isOpen {
            // What Spark put on the list by itself becomes the person's own wish.
            guard open.approval == nil, open.isAutomatic || listens != nil && open.state == .waiting else { return }
            change(id) { ($0.isAutomatic, $0.listens) = (false, listens ?? $0.listens) }
            wish()
            return resume()
        }
        add(id, title: title, listens: listens)
        begin()
    }

    /// What would happen with several articles at once. The person sees the numbers before anything is sent.
    public struct Plan: Sendable, Equatable {
        public struct Article: Sendable, Equatable {
            public let id, title: String
        }
        public internal(set) var articles = [Article]()
        /// Those that have a summary or are on the list already.
        public internal(set) var done = 0
        /// Only audio is there, which is never loaded without a question of its own.
        public internal(set) var silent = 0
        /// Too short, not read yet, or a summary itself.
        public internal(set) var unfit = 0

        public var skipped: String {
            [(done, "已有小结或正在排队"), (silent, "只有音频，要逐篇点「转写」"), (unfit, "正文太短或还没取到")].filter { $0.0 > 0 }.map { "\($0.0)篇\($0.1)" }.joined(separator: "，")
        }
    }

    public func plan(_ ids: [String]) async -> Plan {
        read()
        var plan = Plan()
        for id in ids {
            guard !Task.isCancelled else { break }
            guard job(id)?.isOpen != true else { plan.done += 1; continue }
            guard let material = try? await library.material(id), material.isWorkable else { plan.unfit += 1; continue }
            if material.writer != nil { plan.done += 1 } else if let kind = Self.kind(of: material) {
                if kind == .audio { plan.silent += 1 } else { plan.articles.append(.init(id: id, title: material.title)) }
            } else { plan.unfit += 1 }
        }
        return plan
    }

    /// Puts all of them on the list at once, except those that got their summary since the person was asked.
    public func start(_ articles: [Plan.Article]) async {
        let articles = await plan(articles.map(\.id)).articles
        guard !articles.isEmpty, read() else { return }
        for article in articles where job(article.id)?.isOpen != true { add(article.id, title: article.title) }
        begin()
    }

    func needsTranslationRepair(_ id: String) -> Bool {
        job(id)?.lacksTranslation == true || lacking.contains(id)
    }

    func add(_ id: String, title: String, listens: String? = nil, work: Job.Work? = nil, approval: Approval? = nil) {
        let lacks = needsTranslationRepair(id)
        lacking.remove(id)
        jobs.removeAll { $0.id == id }
        jobs.append(Job(id: id, work: work, title: title, listens: listens, approval: approval, lacksTranslation: lacks ? true : nil))
    }

    /// Nil when there is nothing to read or to hear.
    private static func kind(of material: LocalLibrary.Material) -> Offer.Kind? {
        guard material.isEpisode else { return .article }
        if material.hasWords || material.video != nil || material.transcript != nil || material.isSpoken { return .episode }
        return material.audio != nil ? .audio : nil
    }

    /// A wish of the person goes on by itself. What Spark put on the list and then stopped waits for 「继续」, because it costs money too.
    private func wish() {
        if jobs.contains(where: { $0.isAutomatic && $0.state == .waiting }) { wished = true } else { halt = nil }
    }

    /// New episodes of the subscriptions, when the person wants them done without being asked.
    func arrived(_ id: String, title: String) {
        guard assistant.isAutomatic, assistant.choice != nil, read(), job(id) == nil else { return }
        jobs.append(Job(id: id, title: title, isAutomatic: true))
        write()
    }

    /// The person left a subscription, so nobody wants its new episodes any more.
    func dropAutomatic(of feed: UUID) async {
        guard read() else { return }
        for job in jobs where job.isAutomatic && job.isOpen {
            if (try? await library.feed(of: job.id)) == feed, self.job(job.id)?.isAutomatic == true { remove(job.id) }
        }
    }

    /// Nobody wants them any more. Whatever was asked for by hand stays.
    func dropAutomatic() {
        guard read() else { return }
        for job in jobs where job.isAutomatic && job.isOpen { remove(job.id) }
    }

    // MARK: YouTube

    /// The person does not want to wait. Should YouTube refuse again, the next pause is still longer.
    public func retryYouTube() {
        guard read(), youtube != nil else { return }
        youtube?.isStopped = false
        youtube?.until = .now
        early = false
        alarm?.cancel()
        tellHeld()
        wish()
        resume()
    }

    /// No further try until the person asks. What waits stays on the list.
    public func stopYouTube() {
        guard read(), youtube != nil else { return }
        youtube?.isStopped = true
        early = false
        alarm?.cancel()
        tellHeld()
    }

    private func holds(_ job: Job) -> Bool { job.youtube == true && job.listens == nil && youtube?.holds() == true && !early }

    /// Another network may be let in. One try for each pause, however often the network changes.
    public func networkChanged() {
        guard read(), let pause = youtube, !pause.isStopped, pause.holds(), !pause.usedEarly,
              jobs.contains(where: { $0.awaitsYouTube && $0.listens == nil }) else { return }
        youtube?.usedEarly = true
        early = true
        write()
        resume()
    }

    private func refused(_ blocked: Captions.Blocked, wasEarly: Bool) {
        // A try ahead of time that fails leaves the pause as it was.
        if !wasEarly {
            let stopped = youtube?.isStopped == true
            youtube = YouTubePause.after(youtube, isLimited: blocked.isLimited)
            youtube?.isStopped = stopped
        }
        tellHeld()
        setAlarm()
    }

    /// YouTube answers again.
    private func answeredYouTube() {
        guard youtube != nil else { return }
        youtube = nil
        early = false
        alarm?.cancel()
        for index in jobs.indices where jobs[index].youtube == true {
            jobs[index].youtube = nil
            if jobs[index].state == .waiting { jobs[index].words = Job.queued }
        }
        write()
    }

    private func tellHeld() {
        guard let youtube else { return }
        for index in jobs.indices where jobs[index].awaitsYouTube { jobs[index].words = youtube.words }
        write()
    }

    private func setAlarm() {
        alarm?.cancel()
        guard let youtube, !youtube.isStopped, youtube.until > .now else { return }
        let seconds = youtube.until.timeIntervalSinceNow
        alarm = Task { [weak self] in
            guard (try? await Task.sleep(for: .seconds(seconds))) != nil else { return }
            self?.tellHeld()
            self?.resume()
        }
    }

    public func retry(_ id: String) {
        guard let job = job(id), !job.needsConfirmation, job.approval == nil || job.state == .failed else { return }
        if job.awaitsYouTube { return retryYouTube() }
        change(id) {
            ($0.state, $0.words, $0.isWordless, $0.isAutomatic, $0.broken) = (.waiting, "排队中", false, false, nil)
            if $0.approval == nil { $0.paid = nil }
        }
        wish()
        resume()
    }

    /// Stops it, or takes it off the list. What it brought stays, also the answers that were paid for, so another start asks only for the rest.
    public func remove(_ id: String) {
        if job(id)?.state == .running { current?.cancel() }
        if job(id)?.lacksTranslation == true { lacking.insert(id) }
        // Nobody can start a report again that has left the list.
        if let job = job(id), job.makes { forget([id], after: job.state == .running ? current : nil) }
        jobs.removeAll { $0.id == id }
        write()
    }

    public func clearDone() {
        lacking.formUnion(jobs.filter { !$0.isOpen && $0.lacksTranslation == true }.map(\.id))
        forget(jobs.filter { !$0.isOpen && $0.makes }.map(\.id))
        jobs.removeAll { !$0.isOpen }
        write()
    }

    /// Only after its work has ended, which may still be writing.
    private func forget(_ reports: [String], after work: Task<String, any Error>? = nil) {
        Task { [library] in
            _ = await work?.result
            for id in reports { await library.forgetAnswers(for: .report(id)) }
        }
    }

    /// The person has read why the work stopped.
    public func goOn() {
        if isFull { spent = [] }
        halt = nil
        write()
        resume()
    }

    /// Goes on with what waits. Called whenever the app comes back.
    public func resume() {
        guard work == nil else { return again = true }
        guard read(), halt == nil || wished || isFull, jobs.contains(where: { $0.state == .waiting && !holds($0) && (!isFull || !$0.isAutomatic || wished) }) else { return }
        wished = false
        assistant.reload()
        work = Task {
            await run()
            work = nil
            if again {
                again = false
                resume()
            }
        }
    }

    /// Spark is no longer on the screen.
    public func leave() {
        guard !isAway else { return }
        isAway = true
        if let running { change(running.id) { $0.begun = max(0, ($0.begun ?? 0) - 1) } }
    }

    public func comeBack() {
        guard isAway else { return }
        isAway = false
        if let running { change(running.id) { $0.begun = ($0.begun ?? 0) + 1 } }
    }

    /// Waits for the work that is going on, for a task of the system that keeps the app awake.
    public func finished() async { while let work { await work.value } }

    /// Waits until the work that was paused has ended, whether or not somebody goes on with it afterwards.
    public func paused() async { await work?.value }

    /// Leaves the rest for later.
    public func pause() {
        again = false
        work?.cancel()
        current?.cancel()
    }

    // MARK: Working

    /// There is nothing to read, but perhaps something to listen to.
    private struct Wordless: LocalizedError {
        let hasAudio: Bool
        var errorDescription: String? { hasAudio ? "这一期没有字幕或文字稿。可以下载音频，在这台设备上转写。" : "这一期没有字幕或文字稿，也没有可以下载的音频。" }
    }

    /// The words may be there later.
    private struct Delayed: Error {
        let reason: String
        let cause: any Error
    }

    private func run() async {
        var failures = 0, later = Set<UUID>()
        func next() -> Job? {
            let waiting = jobs.filter { $0.state == .waiting && !later.contains($0.wish) && !holds($0) && (halt == nil || !$0.isAutomatic) }
            // The person's own wishes go first.
            return waiting.first { !$0.isAutomatic } ?? waiting.first
        }
        while !Task.isCancelled, let next = next() {
            let id = next.id
            if next.isAutomatic, next.isCounted != true {
                spent.removeAll { abs($0.timeIntervalSinceNow) >= 86_400 }
                if spent.count >= Self.mostAutomatic {
                    // The person's own wishes still go on.
                    (halt, wished) = (Self.fullDay, false)
                    write()
                    continue
                }
            }
            change(id) { ($0.state, $0.words, $0.begun) = (.running, "正在准备", ($0.begun ?? 0) + (isAway ? 0 : 1)) }
            let task = Task { try await self.work(on: next) }
            current = task
            let result = await task.result
            current = nil
            // Taken off the list, and perhaps put on it again.
            guard job(id)?.wish == next.wish else { continue }
            // It ended in order. Every way from here writes the list.
            change(id, keeps: false) { $0.begun = nil }
            // Meanwhile the person asked for its audio.
            if let now = job(id), now.listens != nil, next.listens == nil {
                change(id) { ($0.state, $0.words) = (.waiting, "排队中") }
                continue
            }
            switch result {
            case .success(let words):
                failures = 0
                change(id) { ($0.state, $0.words, $0.listens) = (.done, words, nil) }
                // The latest twenty tell enough.
                let old = jobs.filter { $0.state == .done }.dropLast(20).map(\.id)
                if !old.isEmpty { jobs.removeAll { old.contains($0.id) && $0.state == .done }; write() }
            case .failure(var error):
                if error is Reconfirm {
                    change(id) { ($0.state, $0.words, $0.requiresReview) = (.failed, Self.message(error), true) }
                    continue
                }
                if let broken = error as? ModelClient.Interrupted, broken.isStorage {
                    // The next answer could not be kept either, and would be paid for again.
                    change(id) { ($0.state, $0.words) = (.waiting, broken.reason) }
                    // An earlier wish does not count against what stopped the work now.
                    (halt, wished) = (broken.reason, false)
                    write()
                    return
                }
                if let broken = error as? ModelClient.Interrupted, broken.isBroken {
                    change(id) { $0.broken = ($0.broken ?? 0) + 1 }
                    if job(id)?.broken ?? 0 >= 3 { error = ModelClient.Failure("和模型服务的连接连续断了3次，先不再试，免得重复付费。请检查网络后重试。") }
                }
                if let reason = Self.interruption(error) ?? (Task.isCancelled ? "已暂停，打开 Spark 时接着做" : nil) {
                    change(id) { ($0.state, $0.words) = (.waiting, reason) }
                    return
                }
                if error is Gone {
                    change(id) { ($0.state, $0.words) = (.done, "这篇已经不在资料库里") }
                    continue
                }
                if error is Captions.Blocked {
                    // It waits with all the others that need YouTube. The rest goes on.
                    later.insert(next.wish)
                    let words = youtube?.words ?? Self.message(error)
                    change(id) { ($0.state, $0.words, $0.youtube) = (.waiting, words, true) }
                    continue
                }
                if let delay = error as? Delayed, next.isAutomatic {
                    let first = next.delayed ?? .now
                    if Date.now.timeIntervalSince(first) < 129_600 {
                        // Captions often come some hours after the video.
                        later.insert(next.wish)
                        change(id) { ($0.state, $0.words, $0.delayed) = (.waiting, delay.reason, first) }
                        continue
                    }
                    error = Wordless(hasAudio: false)
                }
                if let delay = error as? Delayed { error = delay.cause }
                if error is Wordless, next.isAutomatic {
                    // Nobody asked for this one, and its page offers the audio.
                    jobs.removeAll { $0.id == id }
                    write()
                    continue
                }
                change(id) { ($0.state, $0.words, $0.isWordless) = (.failed, Self.message(error), error is Wordless) }
                await look(id)
                if error is Wordless { continue }
                failures += 1
                if failures == 3, jobs.contains(where: { $0.state == .waiting }) {
                    (halt, wished) = ("连续3篇没有做成，先停下了。" + Self.message(error), false)
                    write()
                    return
                }
            }
        }
    }

    /// Why the work waits, for everything that is no failure.
    static func interruption(_ error: any Error) -> String? {
        switch error {
        case let error as ModelClient.Interrupted: error.reason
        case LocalLibrary.Problem.missing: nil
        case let error as LocalLibrary.Problem: error.localizedDescription
        case is CancellationError: "已停下，打开 Spark 时接着做"
        case let error as URLError where [.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff].contains(error.code):
            "没有网络，连上后接着做"
        case let error as URLError where error.code == .cancelled: "已停下，打开 Spark 时接着做"
        default: nil
        }
    }

    /// A host that breaks off says nothing about the network, and must not hold up the others.
    private static func isPaused(_ error: any Error) -> Bool { (error as? URLError)?.code != .networkConnectionLost && interruption(error) != nil }

    static func message(_ error: any Error) -> String {
        switch error {
        case is FeedSource.Failure, is FeedSource.Refused, is URLError: Subscriptions.message(error)
        case let error as any LocalizedError: error.errorDescription ?? "没有做成，请重试。"
        default: "没有做成，请重试。"
        }
    }

    func step(_ id: String, _ words: String) { change(id, keeps: false) { if $0.state == .running { $0.words = words } } }

    private func work(on job: Job) async throws -> String {
        let id = job.id
        if let approval = job.approval {
            let client = try confirmedClient(job, approval)
            guard let input = try? await library.subscriptionInput(id, from: approval.version.source),
                  input.version == approval.version else { throw Reconfirm() }
            if input.material.writer != nil {
                guard job.lacksTranslation == true, approval.translationOnly == true else { throw Reconfirm() }
                let result = try await repairTranslation(input, with: client)
                change(id) { $0.lacksTranslation = nil }
                await library.forgetAnswers(for: .article(id))
                return result
            }
            guard approval.translationOnly != true else { throw Reconfirm() }
            if let words = input.words { return try await write(id, words, input.material, client) }
            return try await sum(up: id, input.material, client)
        }
        if case .review(let review) = job.work { return try await write(review, as: job) }
        if case .brief(let since) = job.work { return try await write(briefSince: since, as: job) }
        guard let material = try await library.material(id) else { throw Gone() }
        if job.work == .translation { return try await translate(id, material) }
        guard !material.isEpisode || material.isSpoken && material.video == nil && material.transcript == nil && !material.hasWords else {
            let words = try await words(of: job, material)
            guard let client = assistant.client else { return "已存下文字记录。选好模型后可以整理" }
            // The words may have brought a title. With another one every question would be new after an interruption.
            return try await write(id, words, try await library.material(id) ?? material, client)
        }
        // A published transcript needs neither transcription nor a generated summary.
        if Gatherings.isBrief(category: material.category, seconds: material.seconds) { return "简讯已有正文，无需小结" }
        return try await sum(up: id, material, try chosen())
    }

    func chosen() throws -> ModelClient {
        guard let client = assistant.client else { throw ModelClient.Failure("还没有选好模型。请到「我的」里的「助手与模型」设置。") }
        return client
    }

    /// Every paragraph in Chinese below its original. What was translated earlier is not sent again.
    private func translate(_ id: String, _ material: LocalLibrary.Material) async throws -> String {
        guard Self.untranslated(material) > 0 else { return "没有要翻译的段落" }
        let client = try chosen(), pieces = await Task.detached { ArticleTranslation.pieces(material.text) }.value
        let places = pieces.indices.filter { pieces[$0].wants }, language = Transcript.language(of: material.text)
        guard !Self.isTooLong(places.map { pieces[$0].source }) else { throw ModelClient.Failure("这篇太长，不翻译。") }
        step(id, "正在翻译\(places.count)段")
        // Nor is a paragraph that is longer than any answer.
        let texts = places.map { pieces[$0].source.count > 12_000 ? "[-]" : pieces[$0].source }, name = language.hasPrefix("en") ? "英文" : SpeechScript.langName(language)
        let (found, problem) = try await SpeechScript.translated(texts, langName: name, batch: ArticleTranslation.batch, prompt: { ArticleTranslation.prompt($0, from: name) }, ask: ask(.article(id), client))
        try Task.checkCancellation()
        let isRepair = pieces.contains(where: \.isTranslated)
        var translations = [String: String]()
        for (number, text) in found where places.indices.contains(number - 1) {
            let piece = pieces[places[number - 1]]
            if let words = ArticleTranslation.usable(text, for: piece, settles: isRepair) { translations[piece.marker + piece.source] = words }
        }
        guard !translations.isEmpty else {
            // After an interruption the next try goes on behind these answers. Without one they would only come again.
            if problem == nil { await library.forgetAnswers(for: .article(id)) }
            if let problem { throw problem }
            // The article has its translation. What the model leaves open is no reason for an error.
            if isRepair { return "其余译文都在，有\(places.count)段模型没有译出" }
            throw ModelClient.Failure("模型给的译文不能用，没有写进文章。可以换一个模型再试。")
        }
        // What is there is worth keeping. Another try asks for the rest only, because it finds these in the text.
        guard let result = try await library.translate(id, translations) else { throw Gone() }
        await library.forgetAnswers(for: .article(id))
        guard result.placed > 0 else { throw ModelClient.Failure("翻译时正文改过了，译文没有写进去。请重试。") }
        await look(id)
        await session?.local?.changed(.init(kind: .doc, id: id), title: result.title, rev: result.rev)
        let missing = result.missing
        if let problem, missing > 0 { throw ModelClient.Failure("已配上\(result.placed)段译文，还缺\(missing)段：" + Self.message(problem) + "重试只补缺的部分。") }
        return "已配上中文译文" + (missing == 0 ? "" : "，有\(missing)段模型没有译出")
    }

    /// The words of an episode: from earlier, from YouTube, from the podcast, and from its audio only when the person said so.
    private func words(of job: Job, _ material: LocalLibrary.Material) async throws -> Transcript {
        let id = job.id
        // Who asks for the audio does so because the words are missing or no good.
        if job.listens == nil, let words = try await library.words(of: id) { return words }
        var words: Transcript?, refusal: (any Error)?
        if job.listens == nil, let address = material.transcript.flatMap(URL.init(string:)) {
            step(id, "正在读取文字稿")
            var request = URLRequest(url: address)
            request.setValue("Spark/1.0", forHTTPHeaderField: "User-Agent")
            do {
                let data = try await load(request).data
                words = await Task.detached { Transcript.published(data, language: nil, seconds: material.seconds) }.value
            } catch {
                // The next way may work, unless there is no network at all.
                if Self.isPaused(error) { throw error }
                // What was taken away does not come back.
                if (error as? FeedSource.Refused).map({ ![404, 410].contains($0.status) }) ?? true { refusal = error }
            }
        }
        if words == nil, job.listens == nil, let video = material.video {
            if let youtube, youtube.holds(), !early {
                // Not one request until the pause is over.
                refusal = Captions.Blocked(isLimited: youtube.isLimited)
            } else {
                step(id, "正在取字幕")
                let wasEarly = early && youtube?.holds() == true
                early = false
                do {
                    let (found, hasCaptions) = try await Captions(load: load).read(video)
                    answeredYouTube()
                    if hasCaptions { words = found }
                } catch {
                    if let blocked = error as? Captions.Blocked { refused(blocked, wasEarly: wasEarly) }
                    if Self.isPaused(error) { throw error }
                    refusal = error
                }
            }
        }
        if words == nil, let language = job.listens, let audio = material.audio.flatMap(URL.init(string:)) {
            let parts: [Transcript.Part]
            do { parts = try await hear(audio, language) { [weak self] words in Task { @MainActor in self?.step(id, words) } } } catch let error as URLError where error.code == .networkConnectionLost {
                // Another try loads all of it again, so the person decides.
                throw ModelClient.Failure("下载音频时连接断了，请重试。")
            }
            guard parts.reduce(0, { $0 + $1.text.count }) >= 50 else { throw ModelClient.Failure("音频里没有听出文字。请核对选的语言。") }
            words = Transcript(parts: parts, language: language, origin: .heard)
        }
        guard let words else {
            if let refusal, !(refusal is Captions.Blocked) {
                let cause: any Error = (refusal as? URLError)?.code == .networkConnectionLost ? ModelClient.Failure("取文字记录时连接断了，请重试。") : refusal
                throw Delayed(reason: "暂时没有取到文字，稍后再试", cause: cause)
            }
            if let refusal { throw refusal }
            let none = Wordless(hasAudio: material.audio != nil)
            throw material.video == nil ? none : Delayed(reason: "还没有字幕，稍后再看", cause: none)
        }
        guard let new = try await library.keep(words, of: id) else { throw Gone() }
        change(id) { ($0.title, $0.listens, $0.delayed, $0.youtube) = (new.title, nil, nil, nil) }
        gotFurther(id)
        await session?.local?.changed(.init(kind: .doc, id: id), title: new.title, rev: new.rev)
        return words
    }

    /// Asks the model, and takes the answer of an earlier attempt where there is one. A question that comes twice
    /// in one attempt wants another answer, which is kept beside the first.
    nonisolated static func question(_ prompt: String, _ client: ModelClient) -> String {
        SparkTransport.fingerprint(Data((client.choice.title + client.choice.base + "\n" + prompt).utf8))
    }

    func ask(_ desk: LocalLibrary.Desk, _ client: ModelClient) -> SpeechScript.Ask {
        actor Asked {
            var all = [String: Int]()
            func times(_ question: String) -> Int { all[question, default: 0] += 1; return all[question]! }
            /// It got no answer, so the next one takes this place. Otherwise a retry would not find it.
            func giveBack(_ question: String) { all[question, default: 1] -= 1 }
        }
        let asked = Asked(), library = library
        // A confirmed subscription client checks and charges per POST, not per prompt.
        let metered: Bool
        if case .article(let id) = desk { metered = job(id)?.approval != nil } else { metered = false }
        return { [weak self] prompt, limit, timeout in
            let plain = Self.question(prompt, client), question = Self.place(plain, await asked.times(plain))
            if let answer = await library.answer(question, for: desk) { return answer }
            // The article may be in the trash by now, and the person may have changed or removed the model.
            if case .article(let id) = desk, await !library.isKept(id) { throw Gone() }
            if !metered {
                guard await self?.assistant.allows(client.choice) == true else { throw ModelClient.Failure("模型或密钥刚刚改过，请重试。", isRefusal: true) }
                if case .article(let id) = desk { try await self?.pay(id) } else if case .report(let id) = desk { try await self?.pay(id) }
            }
            let answer: String
            do { answer = try await client.complete(prompt, limit: limit, timeout: timeout) } catch {
                await asked.giveBack(plain)
                // Nothing was sent, so nothing was paid.
                if !metered, (error as? ModelClient.Interrupted).map({ !$0.isBroken && !$0.isStorage }) == true {
                    if case .article(let id) = desk { await self?.refund(id) } else if case .report(let id) = desk { await self?.refund(id) }
                }
                throw error
            }
            if answer.isEmpty { await asked.giveBack(plain) } else {
                // An answer to a question goes on the screen, also when there is no room for it.
                switch desk {
                case .questions, .organizer: try? await library.store(answer, as: question, for: desk)
                case .article, .report: try await library.store(answer, as: question, for: desk)
                }
            }
            if case .article(let id) = desk { await self?.answered(id) } else if case .report(let id) = desk { await self?.answered(id) }
            return answer
        }
    }

    /// Where the answer lies that a question got the first or a later time in one attempt.
    private nonisolated static func place(_ question: String, _ time: Int) -> String { time == 1 ? question : question + "-\(time)" }

    private func answered(_ id: String) {
        if job(id)?.broken != nil { change(id) { $0.broken = nil } }
        gotFurther(id)
    }

    /// What is there now is not done again, so what ended Spark before is behind it.
    private func gotFurther(_ id: String) {
        let first = isAway ? 0 : 1
        if job(id)?.begun ?? 0 > first { change(id) { $0.begun = first } }
    }

    private func refund(_ id: String) { if job(id)?.paid ?? 0 > 0 { change(id) { $0.paid = ($0.paid ?? 1) - 1 } } }

    /// Before each question. An episode that only waits for its captions costs nothing and takes no place among those of the day.
    private func pay(_ id: String) throws {
        guard let job = job(id) else { return }
        guard job.paid ?? 0 < Self.mostQuestions else {
            throw ModelClient.Failure("已经问了模型\(Self.mostQuestions)次还没有做完，停在「\(job.words)」，免得多花钱。要接着做，请点重试。", isRefusal: true)
        }
        if job.isAutomatic, job.isCounted != true { spent.append(.now) }
        change(id) { ($0.paid, $0.isCounted) = (($0.paid ?? 0) + 1, $0.isAutomatic ? true : $0.isCounted) }
    }

    /// What an attempt decided once for all of its questions.
    private struct Kept: Codable { let title: String; var isTold = false; var mode: String?; var speakers: [String]? }

    private func write(_ id: String, _ words: Transcript, _ material: LocalLibrary.Material, _ client: ModelClient) async throws -> String {
        // A file without paragraphs would be one question that no answer is long enough for.
        let words = words.inPieces()
        let ask = ask(.article(id), client), heading = Self.withoutTags(words.title.isEmpty ? material.title : material.title.hasPrefix("http") ? words.title : material.title)
        // Title and names stand in every question. With others the answers that are paid for would not fit any more.
        let place = Self.question("kept " + words.parts.map { "\($0.at) \($0.speaker ?? "") \($0.text)" }.joined(separator: "\n"), client)
        var kept = await library.answer(place, for: .article(id)).flatMap { try? JSONDecoder().decode(Kept.self, from: Data($0.utf8)) } ?? Kept(title: heading)
        let title = kept.title
        func keep() async throws { try await library.store(String(decoding: JSONEncoder().encode(kept), as: UTF8.self), as: place, for: .article(id)) }
        try await keep()
        let seconds = words.seconds > 0 ? words.seconds : material.seconds
        // A short one is read as fast as its summary.
        let isShort = material.category == "播客"
            ? Gatherings.isBrief(category: material.category, seconds: seconds)
            : material.isSubscribed && (1...180).contains(seconds)
        var summary = EpisodePrompt.Summary()
        if !isShort {
            step(id, "正在写小结")
            summary = EpisodePrompt.parse(try await ask(EpisodePrompt.episode(title: title, seconds: seconds, paragraphs: words.paragraphs), 8000, 600))
        }
        let isTooLong = Self.isTooLong(words.parts.map(\.text))
        // It goes on without names after the service failed twice.
        var isNameless = false
        step(id, "正在分辨发言人")
        var speakers = words.named, failure: (any Error)?
        // Every two hundred paragraphs are a question. A file with thousands of tiny ones is broken.
        if kept.isTold { speakers = kept.speakers.map { .init(mode: kept.mode ?? "multi", speakers: $0) } } else if speakers == nil, !isShort, !isTooLong, words.parts.count <= 4000 {
            let about = words.about.isEmpty ? String(await Self.plain(material.text.prefix(20_000)).prefix(3000)) : words.about
            do {
                let guess = try await SpeakerLabels.label(title: title, paragraphs: words.paragraphs, description: about,
                                                          showTitle: material.isSubscribed ? material.source : words.show, hostName: "",
                                                          dialogue: material.isSubscribed, ask: ask)
                if case .labeled(let found) = guess { speakers = found }
            } catch let problem as ModelClient.Failure {
                // The names stand in every question about the text, so they come first. The second time it goes on without them,
                // unless the service takes no question at all.
                let nameless = Self.question("nameless " + place, client)
                if problem.isRefusal { failure = problem } else if await library.answer(nameless, for: .article(id)) == nil {
                    try await library.store("1", as: nameless, for: .article(id))
                    failure = problem
                } else { isNameless = true }
                if failure != nil, material.writer != nil { throw problem }
            }
        }
        if !kept.isTold, failure == nil, !isNameless {
            (kept.isTold, kept.mode, kept.speakers) = (true, speakers?.mode, speakers?.speakers)
            try await keep()
        }
        step(id, "正在写整理稿")
        var script: SpeechScript.Result?
        // Only an answer that was given without names binds the next try to them. Otherwise it asks for the names again.
        let nameless = isNameless ? String(decoding: try JSONEncoder().encode(Kept(title: title, isTold: true, mode: speakers?.mode, speakers: speakers?.speakers)), as: UTF8.self) : nil
        let isBound = OSAllocatedUnfairLock(initialState: false), store = library
        let write: SpeechScript.Ask = { prompt, limit, timeout in
            let answer = try await ask(prompt, limit, timeout)
            if let nameless, isBound.withLock({ let was = $0; $0 = true; return !was }) { try await store.store(nameless, as: place, for: .article(id)) }
            return answer
        }
        if !isTooLong, failure == nil { do { script = try await SpeechScript.generate(title: title, paragraphs: words.paragraphs, lang: words.language, speakers: speakers, ask: write) } catch {
            // An answer that was no use must not come again. The others are paid for and stay.
            if let useless = error as? SpeechScript.Failure {
                for prompt in useless.prompts { for time in 1...8 { await library.forget(answer: Self.place(Self.question(prompt, client), time), for: id) } }
            }
            // The summary is worth keeping without it, but not in the place of a whole one.
            guard Self.interruption(error) == nil, !Task.isCancelled, !(error is ModelClient.Interrupted), !(error is Gone), !(error is Reconfirm), !isShort, material.writer == nil else { throw error }
            failure = error
        } }
        guard script != nil || !isShort else { throw ModelClient.Failure("整理稿没有写成，请重试。") }
        try Task.checkCancellation()
        var parts = [String]()
        let source = words.origin == .heard ? "本机转写的文字" : words.origin.title
        if !isShort { parts.append(Self.summary(summary, video: material.video, by: client, from: source, of: words.parts.reduce(words.parts.count - 1) { $0 + $1.text.count })) }
        if let script {
            let names = speakers?.mode == "multi" && words.named == nil ? "，发言人是根据上下文推测的" : ""
            parts.append("## 整理稿\n\n*由 \(client.choice.model) 根据\(source)整理\(names)，可能有改写或翻译误差。*\n\n" + EpisodePrompt.contained(script.text.trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        if script?.problem is Reconfirm { throw Reconfirm() }
        try await put(id, parts.joined(separator: "\n\n"), summary, client, incompleteTranslation: script?.problem != nil)
        // What was answered stays, so another try asks only for the rest.
        if let failure { throw ModelClient.Failure("已写好小结。整理稿没有写成：" + Self.message(failure)) }
        if let problem = script?.problem {
            let made = isShort ? "已写好整理稿" : "已写好小结和整理稿"
            throw ModelClient.Failure(made + "，译文没有写全：" + Self.message(problem) + "重试只补缺的部分。")
        }
        await library.forgetAnswers(for: .article(id))
        return isTooLong ? "文字太长，只写了小结" : isShort ? "已写好整理稿" : "已写好小结和整理稿"
    }

    /// About twelve hours of talk. A whole text costs a question for every few pages, and nobody asked what a broken file would cost.
    private static func isTooLong(_ texts: [String]) -> Bool { texts.reduce(0) { $0 + $1.count } > 600_000 }

    /// Away from the screen, because a long text takes a while.
    private nonisolated static func plain(_ text: Substring) async -> String { await Task.detached { ArticleText.plain(String(text)) }.value }

    private static func summary(_ summary: EpisodePrompt.Summary, video: String? = nil, by client: ModelClient, from source: String, of count: Int, most: Int = EpisodePrompt.most, heading: String = "小结") -> String {
        var parts = ["## " + heading]
        if !summary.tldr.isEmpty { parts.append(EpisodePrompt.contained("**\(summary.tldr)**")) }
        let facts = [summary.guests.isEmpty ? "" : "嘉宾：" + summary.guests.joined(separator: "、"),
                     summary.topics.isEmpty ? "" : "话题：" + summary.topics.joined(separator: "、")].filter { !$0.isEmpty }
        if !facts.isEmpty { parts.append(EpisodePrompt.contained(facts.joined(separator: "\n\n"))) }
        parts.append(EpisodePrompt.contained(EpisodePrompt.linked(summary.body, video: video)))
        // Nothing after that was sent.
        let part = count > most ? "的前 \(max(1, most * 100 / count))%" : ""
        parts.append("*由 \(client.choice.model) 根据\(source)\(part)写成，可能有误。*")
        return parts.joined(separator: "\n\n")
    }

    /// An article, or an episode whose words stand in the article itself.
    private func sum(up id: String, _ material: LocalLibrary.Material, _ client: ModelClient) async throws -> String {
        guard material.isWorkable else { throw ModelClient.Failure("正文太短，不用写小结。") }
        let ask = ask(.article(id), client)
        step(id, material.isPaper ? "正在写导读" : "正在写小结")
        // The subscription confirmation covers only these items, not unrelated library tags.
        let used = job(id)?.approval == nil ? try await usedTags(for: id, client) : []
        if material.isPaper {
            let text = await Self.plain(Paper.beforeReferences(ArticleTranslation.original(material.text))[...])
            let guide = EpisodePrompt.parsePaper(try await ask(EpisodePrompt.paper(source: material.source, title: material.title, text: String(text.prefix(Paper.most)), used: used), 4000, 600))
            try await put(id, Self.summary(guide.withoutTopics, by: client, from: "原文", of: text.count, most: Paper.most, heading: "导读"), guide, client)
            await library.forgetAnswers(for: .article(id))
            return "已写好导读"
        }
        guard material.isEpisode else {
            let summary = EpisodePrompt.parseArticle(try await ask(EpisodePrompt.article(source: material.source, title: material.title, text: await Self.plain(ArticleTranslation.original(material.text).prefix(2 * EpisodePrompt.most)), used: used), 4000, 600))
            try await put(id, Self.summary(summary.withoutTopics, by: client, from: "原文", of: material.text.count), summary, client)
            await library.forgetAnswers(for: .article(id))
            return "已写好小结"
        }
        let paragraphs = SpeechScript.splitParagraphs(material.text)
        let summary = EpisodePrompt.parse(try await ask(EpisodePrompt.episode(title: material.title, seconds: material.seconds, paragraphs: paragraphs.map { (0, $0) }), 8000, 600))
        var translations = [String: String]()
        let language = Transcript.language(of: material.text)
        var problem: (any Error)?, missing = 0
        if !language.hasPrefix("zh"), material.writer == nil || job(id)?.lacksTranslation == true, !Self.isTooLong(paragraphs) {
            step(id, "正在翻译文字稿")
            // Pictures and rules look like the cues of a stage, which are not translated.
            // Nor is a paragraph that is longer than any answer.
            let texts = paragraphs.map { $0.count > 12_000 || $0.hasPrefix("![") || $0.hasPrefix("---") || $0.hasPrefix("```") ? "[-]" : $0 }
            let found: [Int: String]
            (found, problem) = try await SpeechScript.translated(texts, langName: SpeechScript.langName(language), ask: ask)
            missing = texts.indices.count { found[$0 + 1] == nil && !TranslationRule.isStageCue(texts[$0]) }
            for (number, text) in found where texts.indices.contains(number - 1) {
                translations[paragraphs[number - 1]] = text
            }
        }
        let made = Self.summary(summary, by: client, from: "原文", of: material.text.count)
        if let problem {
            if problem is Reconfirm { throw Reconfirm() }
            // Paid selections will resume from the saved text under a new confirmation.
            // Other jobs replay the same prompts from the answer cache.
            let partial = job(id)?.approval == nil ? [:] : translations
            try await put(id, made, summary, client, partial, incompleteTranslation: true)
            throw ModelClient.Failure("已写好小结，译文没有写全：" + Self.message(problem) + "重试只补缺的部分。")
        }
        try await put(id, made, summary, client, translations)
        await library.forgetAnswers(for: .article(id))
        if translations.isEmpty { return missing == 0 ? "已写好小结" : "已写好小结，模型给的译文不能用，没有配上" }
        return "已写好小结，文字稿配了译文" + (missing == 0 ? "" : "，有\(missing)段模型没有译出")
    }

    private func put(_ id: String, _ made: String, _ summary: EpisodePrompt.Summary, _ client: ModelClient, _ translations: [String: String] = [:],
                     incompleteTranslation: Bool = false) async throws {
        try Task.checkCancellation()
        let version = job(id)?.approval?.version
        guard let new = try await library.finishReviewed(id, version: version, made: made, tldr: summary.tldr, writer: client.choice.title, translations: translations) else { throw Gone() }
        if incompleteTranslation || job(id)?.lacksTranslation == true {
            change(id) { $0.lacksTranslation = incompleteTranslation ? true : nil }
        }
        // An episode has up to six, as in Spark 1.0. An answer without any takes nothing away.
        let tags = SparkTags.found(summary.topics, most: 6)
        if !tags.isEmpty { session?.local?.store.change(.init(kind: .doc, id: id)) { $0.edit(tags: { $0.give(tags) }) } }
        await look(id)
        await session?.local?.changed(.init(kind: .doc, id: id), title: new.title, rev: new.rev)
        if incompleteTranslation, version != nil { throw Reconfirm(translation: true) }
    }

    /// The tags that this article's question names. They stay the same until it is done, or a retry would be another question and pay again.
    private func usedTags(for id: String, _ client: ModelClient) async throws -> [String] {
        let place = Self.question("tags", client)
        if let text = await library.answer(place, for: .article(id)), let known = try? JSONDecoder().decode([String].self, from: Data(text.utf8)) { return known }
        let used = Array(try await ownTags().prefix(40))
        try await library.store(String(decoding: JSONEncoder().encode(used), as: UTF8.self), as: place, for: .article(id))
        return used
    }

    /// The article that a job belongs to.
    public func page(of job: Job) -> ReaderPage? { session?.local?.page(kind: .doc, id: job.id, title: job.title, updated: 0) }

    /// The words of an episode, for its page.
    public func words(of id: String) async -> Transcript? { try? await library.words(of: id) }

    private static func withoutTags(_ title: String) -> String {
        let short = title.replacing(/(?:\s+#[^\s#\d][^\s#]*)+\s*$/, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        return short.isEmpty ? title : short
    }
}
