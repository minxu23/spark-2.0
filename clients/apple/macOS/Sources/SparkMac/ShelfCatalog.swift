import Foundation
import Observation

struct ShelfMetadata: Sendable, Codable {
    var author = "", venue = "", year = "", subject = "", series = "", speaker = "", format = ""
    var transcriptFor="", reportState="", reportType=""
    var transcriptAudioPath: String?, transcriptAudioSHA256: String?, transcriptAudioRevision: String?
    var episodeURL: URL?
    var fingerprint=""
    var feedID="",feedSource=""
    var seconds = 0
    var audio = "", cover = ""
    var eventDate: Date?
    var published: Date?
    var collected: Date?
    /// The place in the program of a meeting. A summary of the whole meeting has 0.
    var agendaOrder: Int?
    /// 「资料分类」, as the migrated library writes it into every file. Nil for a file that does not say.
    var materialClass: String?
    init(_ meta:[String:String] = [:]) {
        func first(_ keys:String...) -> String {
            for key in keys {
                guard let value = meta[key], !value.isEmpty else { continue }
                if value.unicodeScalars.first(where: { !$0.properties.isWhitespace }) == "[",
                   let a = try? JSONDecoder().decode([String].self,from:Data(value.utf8)) { return a.joined(separator:"、") }
                return value
            }
            return ""
        }
        fingerprint=first("spark_feed_id")
        feedSource=first("source_url")
        feedID=first("video_id","youtube_id","guid","episode_id","spark_subscription_key")
        transcriptFor=first("transcript_for")
        transcriptAudioPath=meta["transcript_audio_path"]
        transcriptAudioSHA256=meta["transcript_audio_sha256"]
        transcriptAudioRevision=meta["transcript_audio_revision"]
        reportState=first("status","状态")
        reportType=first("report_type","类型")
        author = first("authors","author","作者")
        venue = first("venue","journal","conference","期刊")
        if venue.isEmpty && !first("arxiv").isEmpty { venue = "arXiv" }
        year = first("year","published_year","年份")
        if year.isEmpty { year = String(first("published","published_at","date","播出").prefix(4)) }
        if year.count != 4 || !year.utf8.allSatisfy({ (48...57).contains($0) }) { year = "" }
        subject = first("topic","subject","group","主题","分组")
        series = first("series","show","podcast","会议系列")
        speaker = first("speaker","speakers","guest","guests","嘉宾")
        format = first("session_type","track","演讲类型")
        audio = first("audio_file","audio","media_file","video_file")
        agendaOrder = meta["agenda_order"].flatMap { Int($0) }
        materialClass = meta["资料分类"].map { $0.trimmingCharacters(in: .whitespaces) }.flatMap { $0.isEmpty ? nil : $0 }
        cover = first("cover","cover_file","artwork","image")
        if let link = URL(string:first("链接","url","link")), link.scheme=="https", link.host != nil, link.user==nil, link.password==nil {
            episodeURL=link
        }
        let parts = first("duration","duration_seconds","时长").split(separator:":")
        let duration = parts.reduce(0.0) { $0*60 + (Double($1) ?? 0) }
        if duration > 0 && duration < 864000 { seconds = Int(duration) }
        eventDate = Article.contentDate(["date":first("event_date","事件日期")],"")
        published = Article.contentDate(["date":first("published","published_at","date","播出")],"")
        collected = Article.contentDate(["date":first("captured","captured_at","clipped_at","created_at")],"")
    }

    mutating func supplement(_ other:Self) {
        for key in [\Self.author,\.venue,\.year,\.subject,\.series,\.speaker,\.format,\.audio,\.cover] where self[keyPath:key].isEmpty {
            self[keyPath:key] = other[keyPath:key]
        }
        if feedSource.isEmpty {feedSource=other.feedSource}
        if feedID.isEmpty {feedID=other.feedID}
        episodeURL = episodeURL ?? other.episodeURL
        if seconds == 0 { seconds = other.seconds }
        eventDate = eventDate ?? other.eventDate
        published = published ?? other.published
        collected = collected ?? other.collected
    }
}

extension Article {
    var shelfSubject:String {
        if let subject = [meta.subject, tags.first ?? ""].first(where: { !$0.isEmpty }) { return subject }
        if kind == "会议" {
            let track = Meeting.Classification(self).track
            if !track.isEmpty { return track }
        }
        return "未分组"
    }
    var showName:String {
        if !meta.series.isEmpty { return meta.series }
        let path = source.split(separator:"/")
        if let i = path.firstIndex(of:"播客"), i+1 < path.count { return String(path[i+1]) }
        return source
    }
    var podcastDate: Date? { meta.published ?? modified }
    var podcastDateLabel: String {
        podcastDate?.formatted(.dateTime.month().day().locale(Locale(identifier: "zh_CN"))) ?? dateLabel
    }
    var seriesName:String { Meeting.Classification(self).series }
    var eventYear:String { Meeting.Classification(self).year }
    var edition:String {
        let meeting = Meeting.Classification(self)
        return [meeting.series,meeting.year].filter { !$0.isEmpty }.joined(separator:" · ")
    }
    func shelfMatch(_ q:String) -> Bool {
        shelfMatch(q, meetingAlias: "")
    }
    func shelfMatch(_ q:String, meetingAlias:String) -> Bool {
        var fields = [title,source,summary,meta.author,meta.venue,meta.year,meta.speaker,meta.series,meta.subject,meta.format,remark]+tags+tagAliases
        if kind == "会议" {
            let meeting = Meeting.Classification(self)
            fields += [meeting.name, meeting.series, meeting.year, meeting.track, meetingAlias]
        }
        let text = fields.joined(separator:" ").lowercased()
        let query = q.lowercased()
        if text.replacingOccurrences(of:" ",with:"").contains(query.replacingOccurrences(of:" ",with:"")) { return true }
        let words = query.split(whereSeparator:\.isWhitespace)
        if !words.isEmpty && words.allSatisfy({ text.contains($0) }) { return true }
        if kind == "论文", query.count >= 4 && query.count <= 60,
           query.contains(where:{ $0.isIdeographic }) {
            let chars = Array(query.filter { $0.isIdeographic })
            if chars.count >= 4 {
                let grams = zip(chars,chars.dropFirst()).map { String([$0,$1]) }
                if grams.filter({ text.contains($0) }).count*2 >= grams.count { return true }
            }
        }
        return matches(q)
    }
}
private extension Character {
    var isIdeographic:Bool { unicodeScalars.first?.properties.isIdeographic == true }
}

@MainActor @Observable final class ShelfCatalog {
    static let kinds = ["播客","会议","信息","论文","剪藏","简报","随手记","报告"]
    struct Browse {
        var reportState = "", mode = "首页", group = "", year = "", venue = "", status = "", family = "", source = ""
        /// 「2026-03」: the list starts with this month.
        var month = ""
        var limit = 24
        var meetingFormat = ""
        var orderByName = false, orderByYear = false
        var hidePodcastSummary = false
        var oldestPodcastFirst = false
        var anchor:String?
        var filtered:Bool { ![reportState,group,year,venue,status,family,source,month].allSatisfy(\.isEmpty) }
    }
    // Keep scroll events out of the full library filtering and grouping pass.
    @ObservationIgnored var scrollID:String?
    /// Whether the list stands at its top, where the first row it names is below the filters and headings.
    @ObservationIgnored var atTop=false
    var view = Browse() {
        didSet { if oldValue.anchor != view.anchor || oldValue.limit >= view.limit { scrollID=view.anchor } }
    }
    var parent:(Browse,String)?
    var dense = false
    /// Categories that show their covers or groups in place of the plain list.
    private(set) var grouped = Set<String>()
    /// Meetings and podcasts open on their covers, so for them it is the plain list that is remembered.
    private(set) var listed = Set<String>()
    private static let coverFirst:Set<String> = ["会议","播客"]
    var quickReadID: String? {
        didSet { if quickReadID == nil { previewOrder = [] } }
    }
    private var previewOrder: [String] = []
    func preview(_ article: Article, in items: [Article]) {
        previewOrder = items.map(\.id)
        quickReadID = article.id
    }
    func nextPreview(in workspace: Workspace) -> Article? {
        guard let id = quickReadID, let index = previewOrder.firstIndex(of: id),
              previewOrder.indices.contains(index + 1) else { return nil }
        let next = previewOrder[index + 1]
        return workspace.articles.first { $0.id == next && workspace.visibleMedia($0) }
    }
    var directory = false
    var restoring = false
    var order:[String:Int] = [:]
    private(set) var artwork:[String:Int] = [:]
    var shows:[String] = []
    var feeds:[String] = []
    var seen = Set<String>()
    var now = Date.now
    var audio = ShelfAudio()
    private var defaults:UserDefaults?
    private var key = ""
    private(set) var meetingNames: [String: String] = [:]
    private(set) var meetingColors: [String: UInt32] = [:]
    private(set) var summarySites: [String: MeetingBrandSource] = [:]
    @ObservationIgnored private var brandLoads: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var brandFailures: [URL: Date] = [:]

    @discardableResult
    func registerMeetingBrand(_ source: MeetingBrandSource, for series: String,
                              load: @escaping MissingPicture.Load = MissingPicture.loadBrandAsset) -> Task<Void, Never>? {
        guard !MediaWindowCheck.requested, !key.isEmpty, !series.isEmpty, Meeting.approvedRGB(series) == nil,
              meetingColors[series] == nil else { return nil }
        if let existing = brandLoads[series] { return existing }
        let library = key
        let task = Task { [weak self] in
            let color = await source.resolve(load: load)
            guard let self, !Task.isCancelled, key == library else { return }
            brandLoads[series] = nil
            guard let color else { brandFailures[source.site] = .now.addingTimeInterval(3600); return }
            meetingColors[series] = color
            defaults?.set(meetingColors, forKey: key + ".meetingColors")
        }
        brandLoads[series] = task
        return task
    }

    func resolveSummaryBrand(_ series: String) {
        guard let source = summarySites[series], (brandFailures[source.site] ?? .distantPast) < .now else { return }
        registerMeetingBrand(source, for: series)
    }

    func meetingTitle(_ series: String) -> MeetingCoverName {
        if let title = meetingNames[series], let layout = MeetingCoverName.fit(title) { return layout }
        return MeetingCoverName.automatic(series)
    }

    func setMeetingName(_ value: String, for series: String) {
        let name = MeetingCoverName.clean(value)
        guard name.isEmpty || MeetingCoverName.fit(name) != nil else { return }
        meetingNames[series] = name.isEmpty ? nil : name
        defaults?.set(meetingNames, forKey: key + ".meetingNames")
    }

    @ObservationIgnored private var artworkCache: [String: (UInt32?, Date)] = [:]

    func remoteColor(_ source: PodcastArtworkSource) async -> UInt32? {
        guard !MediaWindowCheck.requested else { return nil }
        let libraryKey = key
        let id = source.cacheKey
        let storage = key + ".podcastColor." + id
        if let (color, expiry) = artworkCache[id], expiry > .now { return color }
        if let cache = defaults?.dictionary(forKey: storage), let date = cache["until"] as? Date, date > .now {
            return (cache["rgb"] as? NSNumber)?.uint32Value
        }
        let color = await source.resolve()
        guard !Task.isCancelled, key == libraryKey else { return nil }
        let expiry = Date.now.addingTimeInterval(color == nil ? 3600 : 30 * 86400)
        artworkCache[id] = (color, expiry)
        var entry: [String: Any] = ["until": expiry]
        if let color { entry["rgb"] = NSNumber(value: color) }
        defaults?.set(entry, forKey: storage)
        return color
    }

    private var savedRead = Set<String>()
    private var keys = [String:String]()


    func configure(_ local:LocalLibrary, defaults:UserDefaults?) {
        self.defaults = defaults
        artworkCache.removeAll()
        brandLoads.values.forEach { $0.cancel() }
        brandLoads.removeAll()
        brandFailures.removeAll()
        key = "spark2.shelf."+LibraryWriter.hash(local.location.storageID)
        meetingColors = defaults?.dictionary(forKey: key + ".meetingColors") as? [String: UInt32] ?? [:]
        meetingNames = defaults?.dictionary(forKey: key + ".meetingNames") as? [String: String] ?? [:]
        dense = defaults?.bool(forKey:key+".dense") ?? false
        grouped = Set(defaults?.stringArray(forKey:key+".grouped") ?? [])
        listed = Set(defaults?.stringArray(forKey:key+".listed") ?? [])
        savedRead = Set(defaults?.stringArray(forKey:key+".read") ?? [])
        if let pins = defaults?.stringArray(forKey:key+".shows") { shows = pins }
        if let pins = defaults?.stringArray(forKey:key+".feeds") { feeds = pins }
        audio.configure(defaults,key:key+".audio")
        refresh(local.articles)
        audio.restore(local.articles.filter { $0.kind == "播客" && $0.track(local) != nil })
    }
    enum PodcastLead {
        case playing(Article)
        case reading(Article)
        case listen(Article, resuming: Bool)
        case latest(Article)

        var article: Article {
            switch self {
            case .playing(let article), .reading(let article), .listen(let article, _), .latest(let article):
                return article
            }
        }

        var heading: String {
            switch self {
            case .playing: return "正在播放"
            case .reading: return "接着读"
            case .listen(_, let resuming): return resuming ? "接着听" : "开始收听"
            case .latest: return "最新一期"
            }
        }
    }

    func podcastLead(_ items:[Article],library:LocalLibrary?,history:[String],spots:[String:ReadingSpot]) -> PodcastLead? {
        if audio.playing, let id = audio.active, let item = items.first(where: { $0.id == id }),
           item.track(library) != nil {
            return .playing(item)
        }
        for id in history where spots[id]?.canResume == true {
            if let item = items.first(where: { $0.id == id }) { return .reading(item) }
        }
        if let item = items.first(where: { spots[$0.id]?.canResume == true }) {
            return .reading(item)
        }
        if let id = audio.active, audio.position > 0, audio.duration <= 0 || audio.position < audio.duration,
           let paused = items.first(where: { $0.id == id }), paused.track(library) != nil {
            return .listen(paused, resuming: true)
        }
        if let item = items.first(where: { $0.track(library) != nil }) {
            return .listen(item, resuming: audio.elapsed(item) > 0)
        }
        return items.first.map { .latest($0) }
    }

    func featuredEpisode(_ items:[Article],library:LocalLibrary?,history:[String],spots:[String:ReadingSpot]) -> Article? {
        podcastLead(items, library: library, history: history, spots: spots)?.article
    }
    func refresh(_ items:[Article]) {
        var counters:[String:Int] = [:]
        order = [:]
        let sessions = items.filter { $0.kind == "会议" }.enumerated()
            .sorted { ($0.element.meta.agendaOrder ?? .max, $0.offset) < ($1.element.meta.agendaOrder ?? .max, $1.offset) }.map(\.element)
        var sites = [String: MeetingBrandSource]()
        var conflicting = Set<String>()
        for item in sessions {
            if let source = MeetingBrandSource.summary(item) {
                let series = item.seriesName
                if let other = sites[series], other.site.host != source.site.host { conflicting.insert(series) }
                else if sites[series] == nil { sites[series] = source }
            }
            // The summary is not one of the sessions.
            if item.meta.agendaOrder == 0 || item.isMeetingSummary { continue }
            counters[item.edition,default:0] += 1
            order[item.id] = counters[item.edition]
        }
        summarySites = sites.filter { !conflicting.contains($0.key) }
        keys = Dictionary(uniqueKeysWithValues:items.filter { ["信息","论文","会议"].contains($0.kind) }.map { ($0.id,LibraryWriter.hash($0.id)) })
        seen = Set(keys.compactMap { savedRead.contains($0.value) ? $0.key : nil })
        let podcasts = items.filter { $0.kind == "播客" }
        let names = orderedUnique(podcasts.map(\.showName))
        let sources = Set(items.lazy.filter { $0.kind=="信息" }.map(\.source))
        let available = Set(names)
        shows = shows.filter(available.contains)
        feeds = feeds.filter(sources.contains)
        for name in names where !ShowArt.names.contains(name) && artwork[name] == nil { artwork[name] = artwork.count }
        if let id = audio.active, !podcasts.contains(where:{$0.id==id}) { audio.close() }
    }
    func mark(_ articles:[Article]) {
        // The journal restores podcast visits on reload. Reflect them immediately in this window.
        seen.formUnion(articles.lazy.filter { $0.kind == "播客" }.map(\.id))
        let ids = articles.filter { ["信息","论文","会议"].contains($0.kind) }.map(\.id)
        guard !ids.isEmpty else { return }
        seen.formUnion(ids)
        savedRead.formUnion(defaults?.stringArray(forKey:key+".read") ?? [])
        savedRead.formUnion(ids.compactMap { keys[$0] })
        defaults?.set(Array(savedRead),forKey:key+".read")
    }
    func pin(_ name:String,podcast:Bool) {
        var pins = podcast ? shows : feeds
        if pins.contains(name) { pins.removeAll { $0 == name } }
        else if pins.count < (podcast ? 4:5) { pins.append(name) } else { return }
        if podcast { shows = pins } else { feeds = pins }
        defaults?.set(pins,forKey:key+(podcast ? ".shows":".feeds"))
    }
    func showsGroups(_ kind:String)->Bool { Self.coverFirst.contains(kind) ? !listed.contains(kind) : grouped.contains(kind) }
    func group(_ kind:String,_ on:Bool) {
        if Self.coverFirst.contains(kind) {
            if on { listed.remove(kind) } else { listed.insert(kind) }
            defaults?.set(listed.sorted(),forKey:key+".listed")
        } else {
            if on { grouped.insert(kind) } else { grouped.remove(kind) }
            defaults?.set(grouped.sorted(),forKey:key+".grouped")
        }
        reset()
    }
    func toggleDensity() { dense.toggle(); defaults?.set(dense,forKey:key+".dense") }
    func reset() { view = Browse(); parent = nil; quickReadID = nil; directory = false; restoring = false }
    func drill(_ name:String,workspace:Workspace) {
        if parent == nil {
            var saved=view
            saved.anchor=atTop ? nil : scrollID
            parent=(saved,workspace.shelfQuery)
        }
        view = Browse()
        view.source = name
        if name.localizedCaseInsensitiveContains(workspace.shelfQuery) { workspace.shelfQuery = "" }
    }
    func back(_ workspace:Workspace) {
        let previous = parent
        parent = nil
        restoring = workspace.shelfQuery != (previous?.1 ?? "")
        workspace.shelfQuery = previous?.1 ?? ""
        view = previous?.0 ?? Browse()
    }
    func accepts(_ a:Article,workspace:Workspace) -> Bool {
        if !view.group.isEmpty && a.archiveGroup != view.group { return false }
        // One without a date cannot be placed before or after a month.
        if !view.month.isEmpty && a.shelfMonth.map({ $0 <= view.month }) != true { return false }
        if !view.source.isEmpty {
            let name = a.kind == "会议" ? a.edition : a.kind == "播客" ? a.showName : a.source
            if name != view.source { return false }
        }
        if !view.family.isEmpty && view.family != a.seriesName { return false }
        if !view.year.isEmpty && view.year != (a.kind == "会议" ? a.eventYear : a.meta.year) { return false }
        if !view.venue.isEmpty && view.venue != a.meta.venue { return false }
        if !view.reportState.isEmpty && a.archiveStatus != view.reportState { return false }
        switch view.status {
        case "有笔记": return workspace.noted(a)
        case "未读": return !workspace.isRead(a)
        case "已读": return workspace.isRead(a)
        default: return true
        }
    }
}
func orderedUnique(_ names:[String]) -> [String] {
    var used = Set<String>()
    return names.filter { !$0.isEmpty && used.insert($0).inserted }
}
extension Workspace {
    var category:Bool { ShelfCatalog.kinds.contains(libraryScope) }
    /// Whether the open category shows its covers or groups.
    var showsGroups:Bool { category && catalog.showsGroups(libraryScope) }
    func noted(_ item:Article) -> Bool {
        item.hasNotes || !item.remark.isEmpty || item.documents.contains { journal?.annotated($0.path) == true }
    }
    /// The meetings that have sessions. Only there do summaries stand apart, so that no meeting loses its cover.
    var meetingsWithSessions:Set<String> { Set(articles.lazy.filter { $0.kind == "会议" && !$0.isMeetingSummary }.map(\.edition)) }
    func visibleMedia(_ item: Article) -> Bool {
        item.kind == libraryScope && (item.kind == "播客" || item.kind == "会议") && !isFolded(item) &&
            (place == "全部" || item.place == place) && (ownership == "全部" || item.ownership == ownership)
    }
    var categoryItems:[Article] {
        let sessions = libraryScope == "会议" && shelfQuery.isEmpty ? meetingsWithSessions : []
        let filtered=articles.filter { jobs?.organization.entries[$0.id]?.folded != true && (!($0.isShowSummary || $0.isRoundup) || !shelfQuery.isEmpty) && !(!sessions.isEmpty && $0.isMeetingSummary && sessions.contains($0.edition)) && $0.kind == libraryScope && (place=="全部" || $0.place==place) && (ownership=="全部" || $0.ownership==ownership) }
        guard libraryScope=="信息",let jobs else {return filtered}
        let groups=Dictionary(grouping:jobs.subscriptions.filter{$0.kind=="信息"},by:\.title)
        return filtered.map { item in
            var copy=item
            if let matches=groups[item.source],matches.count==1,let feed=matches.first,feed.legacyGroup != nil {
                copy.meta.subject=feed.groupName
            }
            return copy
        }
    }
}


extension ReadingSpot {
    var canResume: Bool {
        if let percent { return percent > 0 && percent < 100 }
        return imported && block > 0
    }
}
