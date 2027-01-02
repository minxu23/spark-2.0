import Foundation
import Observation

enum Space: String, CaseIterable {
    case today = "今天", library = "书架", review = "复盘", profile = "我的"

    var symbol: String {
        switch self {
        case .today: "sun.horizon"
        case .library: "books.vertical"
        case .review: "clock.arrow.circlepath"
        case .profile: "person.crop.circle"
        }
    }
}

enum Inspector: String {
    case notes = "我的笔记", assistant = "助手"
}

struct Destination: Equatable {
    let space: Space
    var articleID: String?
    var paragraph: Int?
    var inspector: Inspector?
    /// Research project shown in the library.
    var project: String?
    /// One judgement of that project.
    var thesis: String?
    /// Part of the review pages.
    var review: ReviewPlace?
}

enum ServiceConnectionStatus: Equatable {
    case configured, verified, offline, authorizationExpired
}

@MainActor
@Observable
final class Workspace {
    @ObservationIgnored let publicDrafts = PublicationDrafts()
    var services = [ServiceLink]() {
        didSet {
            let sources = Set(services.map(\.searchSource))
            serviceDraftSessions = serviceDraftSessions.filter { sources.contains($0.key) }
            for source in sources where serviceDraftSessions[source] == nil {
                serviceDraftSessions[source] = UUID()
            }
            interruptedDrafts.retainSources(sources)
            let sessions = Set(services.map(\.connectionSession))
            publicDrafts.retain(sessions)
            connectionStatuses = connectionStatuses.filter { sessions.contains($0.key) }
            connectionChecks = connectionChecks.filter { sessions.contains($0.key) }
            research.connect(services)
        }
    }
    private var connectionStatuses = [UUID: ServiceConnectionStatus]()
    private var connectionChecks = [UUID: UUID]()
    private var interruptedDrafts = ServiceSearchDrafts()
    private var serviceDraftSessions = [ServiceSearchResults.Source:UUID]()

    func connectionStatus(for link: ServiceLink) -> ServiceConnectionStatus {
        connectionStatuses[link.connectionSession] ?? .configured
    }

    func isCheckingConnection(_ link: ServiceLink) -> Bool {
        connectionChecks[link.connectionSession] != nil
    }

    func checkConnection(_ link: ServiceLink) async {
        let session = link.connectionSession
        guard connectionChecks[session] == nil, services.contains(where: { $0.connectionSession == session }) else { return }
        let check = UUID()
        connectionChecks[session] = check
        defer {
            if connectionChecks[session] == check { connectionChecks[session] = nil }
        }

        let result: ServiceConnectionStatus
        do {
            let info = try await link.api.capabilities()
            let expected = link.info
            let matches = info.workspace.utf8.elementsEqual(expected.workspace.utf8)
                && info.service == expected.service && info.member.utf8.elementsEqual(expected.member.utf8)
                && info.role == expected.role && info.paired == expected.paired
            result = matches ? .verified : .authorizationExpired
        } catch is CancellationError {
            return
        } catch let failure as ServiceConnection.Failure where failure.code == 401 || failure.code == 403 {
            result = .authorizationExpired
        } catch {
            result = .offline
        }
        guard !Task.isCancelled, connectionChecks[session] == check else { return }
        connectionStatuses[session] = result
    }

    /// Work that exists only in memory, one line for each kind. It goes when this workspace closes, or with the one
    /// connection that is named.
    func unsent(with link: ServiceLink? = nil) -> [String] {
        [(publicDrafts.unpublished(link?.connectionSession), "条未发布的公开内容"),
         (interruptedDrafts.count(link?.searchSource), "份没有写回服务的文稿修改"),
         (research.unsent(link), "条没有送达服务的研究项目修改"),
         (link == nil ? jobs?.review.drafts.count ?? 0 : 0, "份没有打开的报告草稿")]
            .filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }
    }

    func serviceDraftSession(for link: ServiceLink) -> UUID? {
        serviceDraftSessions[link.searchSource]
    }

    @discardableResult
    func keepServiceDraft(_ text: String, for hit: ServiceSearchResults.Hit, session: UUID) -> Bool {
        guard serviceDraftSession(for:hit.link) == session else { return false }
        return interruptedDrafts.keep(text,for:hit)
    }

    func serviceDraftRevision(for hit: ServiceSearchResults.Hit, session: UUID) -> Int? {
        guard serviceDraftSession(for:hit.link) == session else { return nil }
        return interruptedDrafts.recovery(for:hit)?.revision
    }

    func recoverServiceDraft(for hit: ServiceSearchResults.Hit, session: UUID) async throws -> ServiceSearchDrafts.Draft? {
        guard serviceDraftRevision(for:hit,session:session) != nil else { return nil }
        let info = try await hit.link.api.capabilities()
        try Task.checkCancellation()
        let expected = hit.link.info
        guard info.workspace.utf8.elementsEqual(expected.workspace.utf8),
              info.service == expected.service, info.member.utf8.elementsEqual(expected.member.utf8),
              info.role == expected.role, info.paired == expected.paired,
              ["owner", "member"].contains(info.role) else { throw ServiceConnection.Failure(code:403) }
        guard serviceDraftSession(for:hit.link) == session else { return nil }
        let current = try await hit.readCurrent()
        try Task.checkCancellation()
        guard serviceDraftSession(for:hit.link) == session else { return nil }
        return interruptedDrafts.recovery(for:.init(link:hit.link,doc:current))
    }

    func forgetServiceDraft(for hit: ServiceSearchResults.Hit, session: UUID) {
        guard serviceDraftSession(for:hit.link) == session else { return }
        interruptedDrafts.forget(hit)
    }

    let receipts: SyncReceipts
    var route = Destination(space: .today)
    private var history: [Destination] = []
    var inShelfDetail: Bool { route.space == .library && route.articleID == nil && route.project == nil && category && catalog.parent != nil }
    var canGoBack: Bool { inShelfDetail || !history.isEmpty }
    var shelfOrder = "最新在前"
    var meetingName:String?
    let catalog = ShelfCatalog()
    let research = InvestmentStore()
    var libraryScope = "全部" {
        didSet {
            if oldValue != libraryScope { meetingName = nil; catalog.reset(); shelfQuery = "" }
        }
    }
    var scopedFolder: String? {
        isLocal && libraryScope.hasPrefix("folder:") ? String(libraryScope.dropFirst(7)) : nil
    }
    var search = ""
    /// Narrows the list of sources.
    var sourceQuery = ""
    var profileTab = ProfileTab.library
    var shelfQuery = ""
    var shelfServiceLocation: ShelfServiceLocation = .local
    var shelfSearchRequest = 0
    var place = "全部"
    var ownership = "全部"
    /// The choice under 「推荐」, and those that were passed over since the window opened.
    var pickedIDs: [String] = []
    @ObservationIgnored var passedPicks = Set<String>()
    var hasMorePicks = false
    let todaySpot = ScrollSpot()
    var later: Set<String> = ["grid", "training"]
    var briefRead = false
    let quietDay: Bool
    private(set) var local: LocalLibrary?
    var isLocal: Bool { local != nil }
    var continuation:Article? {
        guard isLocal else {return resumeArticle}
        guard let id=recentlyRead.first(where:{ id in
            jobs?.organization.entries[id]?.folded != true && (progress[id] ?? 1)<100 && progress[id] != 0
        }) else {return nil}
        return local?.articles.first{$0.id==id}
    }
    var canResume: Bool { continuation != nil }
    var journal: ReadingJournal?
    var jobs: LibraryJobs?
    /// The vault of 1.0 beside the open library, shared by its page and the privacy settings.
    private(set) var vault: VaultSession?
    var toolTab = "网页链接"
    var showTools = false
    func tools(_ tab:String) { collectKind = nil; toolTab = tab; showTools = true }
    /// The category the paste-a-link form starts with, when a page asked for one.
    var collectKind: String?
    /// 播客页的「收录单集」：贴一期的链接收录下来，不订阅节目。
    func collectEpisode() { tools("网页链接"); collectKind = "播客" }
    /// The local article whose sharing page is open. Opening the page sends nothing.
    var sharing: Article?
    var trashing: Article?
    var trashProblem: String?
    /// The picture that was just taken out of an article, while that can be undone.
    var removedPicture: ArticlePictureTrash.Removed?
    var pictureProblem: String?
    func canShare(_ article: Article) -> Bool {
        local?.articles.contains { $0.id == article.id && !$0.sections.isEmpty } == true
    }
    func share(_ article: Article) {
        if canShare(article) { sharing = article }
    }
    var savedSpots: [String:ReadingSpot] = [:]
    var recentlyRead: [String] = []
    var episodeLanguageID: String?
    var episodeInfoRequest: UUID?
    /// Asks the open article for its right column. A narrow window shows the contents over the text instead.
    struct ColumnRequest: Equatable { let id = UUID(); var open = false }
    var columnRequest: ColumnRequest?
    var bilingualArticleID: String?
    private var languageDefaults: UserDefaults?
    var readingLanguage = "zh" {
        didSet { languageDefaults?.set(readingLanguage, forKey: "spark2.reader.language") }
    }
    var readerNotes: [ReaderNote] = []
    var readerJump: ReaderJump?
    var pendingCitation: ReviewExtract?
    init(quietDay: Bool = CommandLine.arguments.contains("--quiet-day"), local: LocalLibrary? = nil, defaults: UserDefaults? = nil) {
        receipts = SyncReceipts(defaults)
        let languageStore: UserDefaults? = MediaWindowCheck.requested ? nil : (defaults ?? .standard)
        languageDefaults = languageStore
        if let value = languageStore?.string(forKey: "spark2.reader.language"),
           ["zh","en","both"].contains(value) { readingLanguage = value }
        self.quietDay = quietDay
        if let defaults { research.defaults = defaults }
        defer { ServiceExit.workspaces.add(self) }
        ServiceExit.research.add(research)
        if let local {
            let local = local.bound(defaults)
            self.local = local
            progress = [:]
            journal = ReadingJournal(local.location, defaults: defaults)
            catalog.configure(local,defaults:defaults)
            jobs = LibraryJobs(local.location,defaults:defaults)
            vault = VaultSession(near: local.location.folder,
                                 memory: MediaWindowCheck.requested ? nil : (defaults ?? .standard, "spark2.vault." + local.location.storageID))
            restoreReading()
            if let defaults, !MediaWindowCheck.requested { watch = ChangeWatch(local.location, defaults: defaults, root: defaults === UserDefaults.standard ? MaterialShelf.own : .temporaryDirectory.appendingPathComponent("SparkWatch-\(UUID().uuidString)")) }
            if let defaults, !MediaWindowCheck.requested { reminder = TrackingReminder(space: BrainSubjectSettings.personal(local.location).space, defaults: defaults, notifies: defaults === UserDefaults.standard) }
            research.attach(local)
            research.subscriptions = { [weak self] in self?.jobs }
            go(.library)
        } else { catalog.refresh(articles) }
    }

    func restoreReading() {
        guard let local, let journal else { return }
        later = Set(local.articles.filter { journal.flag("later", $0.id) ?? $0.wasLater }.map(\.id))
        stars = Set(local.articles.filter { journal.flag("star", $0.id) ?? $0.wasStarred }.map(\.id))
        let saved = journal.saved(local.articles)
        catalog.seen.formUnion(saved.map { $0.0.id })
        recentlyRead = saved.map { $0.0.id }.reversed()
        savedSpots = [:]
        progress = [:]
        for (item,spot) in saved {
            savedSpots[item.id] = spot
            progress[item.id] = spot?.percent
        }
        resumeArticle = saved.last?.0 ?? evidence
    }
    func toggleFlag(_ article: Article, star: Bool, manual:Bool = true) {
        // Another window of the same library may have changed tags or folders since this one read them.
        if manual, let jobs, case var changes = jobs.latestOrganization(),
           changes.history.contains(where:{(star ? $0.previousStars[article.id] : $0.previousLater?[article.id]) != nil}) {
            for i in changes.history.indices {
                if star { changes.history[i].previousStars.removeValue(forKey:article.id) }
                else { changes.history[i].previousLater?.removeValue(forKey:article.id) }
                if changes.history[i].previousLater?.isEmpty == true { changes.history[i].previousLater = nil }
            }
            changes.history.removeAll { $0.previousStars.isEmpty && $0.before.isEmpty && $0.previousLater == nil && $0.aliasEdits == nil }
            jobs.organization=changes
        }
        if star {
            stars.formSymmetricDifference([article.id])
            journal?.setFlag("star",article.id,value:stars.contains(article.id))
        } else {
            later.formSymmetricDifference([article.id])
            journal?.setFlag("later",article.id,value:later.contains(article.id))
        }
    }
    func importReading(_ data: Data) throws -> String {
        guard let local, var copy = journal else { throw LibraryIssue.unavailable }
        let result = try copy.restore(data, in: local)
        journal = copy
        restoreReading()
        return result.summary
    }
    func recordSpot(_ article: Article, _ spot: ReadingSpot) {
        guard isLocal, route.articleID == article.id, savedSpots[article.id] != spot else { return }
        journal?.record(article.id, spot)
        savedSpots[article.id] = spot
        recentlyRead.removeAll { $0 == article.id }
        recentlyRead.insert(article.id, at: 0)
        if recentlyRead.count > 300 { recentlyRead.removeLast() }
        progress[article.id] = spot.percent
        resumeArticle = article
    }

    func reload(_ refreshed: LocalLibrary,editedPath:String?=nil) {
        guard local?.location == refreshed.location else { return }
        let refreshed=refreshed.bound(journal?.preferences,editedPath:editedPath)
        local = refreshed
        vault?.look(near: refreshed.location.folder)
        research.attach(refreshed)
        journal?.syncAliases()
        let current=Dictionary(uniqueKeysWithValues:refreshed.articles.map{($0.id,$0)})
        jobs?.sources = (jobs?.sources ?? []).compactMap{current[$0.id]}
        catalog.refresh(refreshed.articles)
        restoreReading()
        let ids = Set(refreshed.articles.map(\.id))
        selection.formIntersection(ids)
        stars.formIntersection(ids)
        later.formIntersection(ids)
        progress = progress.filter { ids.contains($0.key) }
        readPositions = readPositions.filter { ids.contains($0.key) }
        resumeArticle = refreshed.articles.first { $0.id == resumeArticle.id } ?? evidence
        history.removeAll { $0.articleID.map { !ids.contains($0) } ?? false }
        if let id = route.articleID, !ids.contains(id) { go(.library) }
        recordMaterial()
    }
    @ObservationIgnored var recording: Task<Void, Never>?
    /// Nil for the sample library, and in checks that must not touch the preferences.
    private(set) var watch: ChangeWatch?
    private(set) var reminder: TrackingReminder?
    @ObservationIgnored private var unscannedSaves = 0

    @ObservationIgnored private var indexing: Task<Void, Never>?

    /// Makes the search index of a library that opened without one. Until then a search reads all texts.
    func indexText(previous: TextIndex? = nil, root: URL? = nil) {
        guard let local, local.index == nil else { return }
        let articles = local.articles, generation = local.generation
        let cacheRoot = journal?.preferences === UserDefaults.standard
            ? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first : nil
        let snapshot = (root ?? cacheRoot).map { SearchSnapshot(location: local.location, root: $0) }
        indexing?.cancel()
        indexing = Task { [weak self] in
            let work = Task.detached(priority: .utility) { try? TextIndex(articles, previous: previous, snapshot: snapshot) }
            let index = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled, let self, self.local?.generation == generation else { return }
            self.local?.index = index
        }
    }

    /// A file was added while a task held the library. Shows it once the task has ended.
    func rescanWhenIdle() {
        guard let jobs, let location = local?.location else { return }
        unscannedSaves += 1
        guard unscannedSaves == 1 else { return }
        Task {
            defer { unscannedSaves = 0 }
            while true {
                await jobs.waitUntilIdle()
                guard self.jobs === jobs, jobs.service.permits(location), let current = local else { return }
                let known = unscannedSaves
                guard let fresh = try? await LocalLibrary.load(LocalLibrary.scan(location), replacing: current) else {
                    jobs.log.insert("请刷新书架，查看刚保存的资料。", at: 0)
                    return
                }
                guard self.jobs === jobs, jobs.service.permits(location) else { return }
                if jobs.holdsLibrary || known != unscannedSaves { continue }
                reload(fresh)
                return
            }
        }
    }
    func finishBrief() {
        briefRead = true
        go(.today)
    }
    var brainSource: String?
    var brainReview: UUID?
    var selection: Set<String> = []
    var selectedMaterials: [Article] { articles.filter { selection.contains($0.id) } }
    var previewMaterials: [Article] { selection.isEmpty && !isLocal ? [evidence, Article.samples[4]] : selectedMaterials }
    var shelfItems: [Article] {
        let query = shelfQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return filteredShelf(articles).filter { query.isEmpty || $0.matches(query) }
    }
    func filteredShelf(_ candidates: [Article]) -> [Article] {
        if isLocal && libraryScope == "最近阅读" {
            let index = Dictionary(uniqueKeysWithValues: candidates.map { ($0.id,$0) })
            return recentlyRead.compactMap { index[$0] }
        }
        let sessions = shelfQuery.isEmpty && ["全部", "会议"].contains(libraryScope) ? meetingsWithSessions : []
        let results = candidates.filter { item in
            if !sessions.isEmpty && item.isMeetingSummary && sessions.contains(item.edition) { return false }
            guard place == "全部" || item.place == place,
                  ownership == "全部" || item.ownership == ownership else { return false }
            // A programme's summary is found by searching for it, and stands in no list of issues.
            if (item.isShowSummary || item.isRoundup) && shelfQuery.isEmpty && ["全部", "播客"].contains(libraryScope) { return false }
            if let scopedFolder { return item.source == scopedFolder && !item.isShowSummary && !item.isRoundup }
            switch libraryScope {
            case "全部": return true
            case "会议": return item.kind == "会议" && (meetingName == nil || Meeting.name(item) == meetingName) && catalog.accepts(item,workspace:self)
            case _ where category: return item.kind == libraryScope && !isFolded(item) && catalog.accepts(item,workspace:self)
            case "与我共享": return item.ownership == "与我共享"
            case "星标": return stars.contains(item.id)
            case "稍后再读": return later.contains(item.id)
            case "我的笔记": return item.hasNotes || item.id == evidence.id || item.kind == "随手记"
                    || item.documents.contains { journal?.annotated($0.path) == true }
            case "主题": return ["grid", "clip", "brief"].contains(item.id)
            default: return item.kind == libraryScope || (!isLocal && item.source == libraryScope)
            }
        }
        switch shelfOrder {
        case "按标题": return results.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case "未读在前":
            let dated = isLocal ? results.sorted { ($0.modified ?? .distantPast) > ($1.modified ?? .distantPast) } : results
            let unread = Set(dated.lazy.filter { !self.isRead($0) }.map(\.id))
            return dated.filter { unread.contains($0.id) } + dated.filter { !unread.contains($0.id) }
        case "最早在前": return results.sorted { ($0.modified ?? .distantPast) < ($1.modified ?? .distantPast) }
        default: return isLocal ? results.sorted { ($0.modified ?? .distantPast) > ($1.modified ?? .distantPast) } : results
        }
    }
    func resetFilters() {
        catalog.reset()
        place = "全部"; ownership = "全部"; shelfQuery = ""
    }
    func toggleMaterial(_ article: Article) {
        if !selection.insert(article.id).inserted { selection.remove(article.id) }
    }
    var readPositions: [String: Int] = [:]
    private(set) var progress = ["grid": 63]
    private(set) var resumeArticle = Article.samples[1]
    func recordReading(_ article: Article, paragraph: Int, percent: Int) {
        guard article.id == route.articleID, route.space != .profile else { return }
        if article.id == "brief" {
            if percent >= 100 { briefRead = true }
            return
        }
        readPositions[article.id] = paragraph
        progress[article.id] = max(progress[article.id] ?? 0, min(100, max(0, percent)))
        resumeArticle = article
    }
    let previousQuestion = "如果每次推理更便宜，为什么数据中心还在扩建？"
    var questionDraft = ""
    var continuing: Bool { route.space == .review && history.first?.space == .today }
    func resumeDiscussion() {
        history.append(route)
        route = Destination(space: .review, review: .ask)
        if questionDraft.isEmpty { questionDraft = previousQuestion }
    }
    var discussionDraft: String {
        get { continuing ? questionDraft : assistantDraft }
        set { if continuing { questionDraft = newValue } else { assistantDraft = newValue } }
    }

    var stars: Set<String> = []
    var reports: [Article] = []
    var reportSources: [String:[Article]] = [:]
    private var capturedLinks: [Article] = []
    var focus = false
    var location: Int?
    private var answerText: String?
    private var questionAnswer: String?
    var answer: String? {
        get { continuing ? questionAnswer : answerText }
        set { if continuing { questionAnswer = newValue } else { answerText = newValue } }
    }
    var assistantDraft = ""
    var previewTitle: String?
    let evidence = Article.samples[1]

    var articles: [Article] {
        if let local {
            guard let state=jobs?.organization,!state.entries.isEmpty || state.merged?.isEmpty == false else {return local.articles}
            let merged=state.merged ?? [:]
            return local.articles.map { item in
                let added=state.entries[item.id]?.tags ?? []
                guard !added.isEmpty || !merged.isEmpty && item.tags.contains(where:{merged[$0] != nil}) else {return item}
                var a=item
                let tags=item.tags+added
                a.tags=orderedUnique(tags.map{merged[$0] ?? $0})
                if !merged.isEmpty {a.tagAliases=orderedUnique(item.tagAliases+tags.filter{merged[$0] != nil})}
                return a
            }
        }
        return reports + capturedLinks + Article.shelf.filter { !quietDay || $0.id != "brief" }
    }
    var selected: Article? { articles.first { $0.id == route.articleID } }

    func go(_ space: Space) {
        if space == .today { place = "全部"; ownership = "全部" }
        route = Destination(space: space)
        history = []
        focus = false
        location = nil
        search = ""
    }

    func open(_ article: Article, paragraph: Int? = nil) {
        catalog.mark([article])
        pendingCitation = nil
        var previous = route
        previous.paragraph = location
        history.append(previous)
        route = Destination(space: route.space, articleID: article.id, paragraph: paragraph)
        location = paragraph
        focus = false
    }

    /// From the sidebar a project starts a new trail. From anywhere else it can be left with Back.
    func open(project id: String, thesis: String? = nil, fresh: Bool = false) {
        if fresh { history = [] } else if route.project != id || route.thesis != thesis {
            var previous = route
            previous.paragraph = location
            history.append(previous)
        }
        route = Destination(space: .library, project: id, thesis: thesis)
        if research.notice?.project == id, research.notice?.text.hasPrefix("已加入") == true { research.notice = nil }
        location = nil
        focus = false
        search = ""
    }

    /// The articles of one source. Back leads to the page it was opened from.
    func open(source name: String) {
        var previous = route
        previous.paragraph = location
        history.append(previous)
        resetFilters()
        libraryScope = "folder:" + name
        route = Destination(space: .library)
        location = nil
        focus = false
        search = ""
    }

    var reviewPlace: ReviewPlace { route.review ?? .page(.overview) }
    let reviewSpots = ScrollSpots<ReviewPlace>()
    var sampleReview: [Bool: SampleReviewAnswer] = [:]

    /// The pages in a row under 「复盘」 take each other's place. Any other one can be left with Back.
    func show(_ place: ReviewPlace, fresh: Bool = false) {
        if fresh { go(.review) }
        let isOpen = route.space == .review && route.articleID == nil
        guard !isOpen || reviewPlace != place else { return }
        if !fresh {
            if isOpen, case .page = place, case .page = reviewPlace {} else {
                var previous = route
                previous.paragraph = location
                history.append(previous)
            }
        }
        route = Destination(space: .review, review: place)
        location = nil
        focus = false
        search = ""
    }

    func select(_ article: Article) {
        catalog.mark([article])
        if route.articleID == nil {
            open(article)
        } else if route.articleID != article.id {
            route = Destination(space: route.space, articleID: article.id)
            location = readPositions[article.id]
        }
    }

    func back() {
        if focus { focus = false; return }
        if inShelfDetail { catalog.back(self); return }
        if let previous = history.popLast() {
            route = previous
            location = previous.paragraph
        }
    }

    /// The right column of the reading page, with the contents and the notes.
    func showColumn(_ open: Bool, _ prefs: ReaderPreferences) {
        if open {
            focus = false
            route.inspector = nil
        }
        prefs.layout.column = open
    }

    func toggleInspector(_ inspector: Inspector) {
        focus = false
        route.inspector = route.inspector == inspector ? nil : inspector
    }

    func answerQuestion() {
        guard !isLocal else { return }
        guard !discussionDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        answer = "示例资料区分了单次推理能耗与设施总用电。如果请求量的增长快于效率改善，总用电仍可能增加。"
    }

    static func webURL(_ input: String) -> URL? {
        guard let url = URL(string: input.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host(), !host.isEmpty else { return nil }
        return url
    }

    func captureLink(_ input: String) -> Bool {
        guard !isLocal, let url = Self.webURL(input) else { return false }
        let article = Article(id: UUID().uuidString, kind: "剪藏", source: url.host() ?? "网页",
                              title: url.absoluteString, summary: "已收录网址。", sections: [url.absoluteString])
        capturedLinks.insert(article, at: 0)
        resetFilters()
        libraryScope = "剪藏"
        go(.library)
        return true
    }

    func saveReport(_ title: String) {
        guard !isLocal else { return }
        let report = Article(
            id: "report-\(reports.count + 1)", kind: "报告", source: "示例复盘", title: title,
            summary: "从样例资料回顾算力与电力的关系。",
            sections: ["单次推理能耗下降后，仍需结合请求量和设备运行时间检查设施总用电。",
                       "值得继续追踪的证据包括机柜运行时间与电网实际接入周期。"]
        )
        reportSources[report.id] = previewMaterials
        reports.insert(report, at: 0)
        previewTitle = nil
        open(report)
    }
}
