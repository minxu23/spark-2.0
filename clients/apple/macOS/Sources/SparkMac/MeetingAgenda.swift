import enum SparkMobile.ForeignJSON
import Foundation

/// One recorded session of a meeting, before it is collected.
struct MeetingTopic: Identifiable, Equatable, Sendable {
    /// The number of the video.
    let id: String
    var title: String
    var seconds = 0
    var place: MeetingAgenda.Place?
    var url: URL { URL(string: "https://www.youtube.com/watch?v=" + id)! }
}

/// Reads the public agenda page of a meeting. Scripts of the page are never run.
struct MeetingAgenda: Sendable {
    struct Place: Equatable, Sendable {
        var order: Int
        var day = "", time = "", track = "", title = "", speaker = ""

        /// Only for a new note. Values lose the characters that would end them.
        var fields: String {
            [("agenda_day", day), ("agenda_time", time), ("track", track), ("speaker", speaker)].reduce("agenda_order: \(order)\n") { text, field in
                let value = field.1.replacing("\"", with: "”").replacing("\\", with: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ")
                return value.isEmpty ? text : text + "\(field.0): \"\(value)\"\n"
            }
        }
        var label: String { [day, time, track].filter { !$0.isEmpty }.joined(separator: " · ") }
    }

    /// Places by video number.
    var places = [String: Place]()
    /// Sessions that have a title and a time but no link to a video.
    var sessions = [Place]()

    // MARK: - Page

    init() {}

    init(page: String) {
        let root = MeetingPage(page).root
        let tabs = root.all("agenda-tab").map(\.text)
        let found = root.all("resource-container")
        let containers = found.isEmpty ? [root] : found
        var days = [String]()
        var rows = [(key: [Int], video: String, place: Place)]()
        for (track, container) in containers.enumerated() {
            let label = found.isEmpty || track >= tabs.count ? "" : tabs[track]
            let split = label.range(of: " - ", options: .backwards)
            let name = split.map { String(label[..<$0.lowerBound]) } ?? label, day = split.map { String(label[$0.upperBound...]) } ?? ""
            if !days.contains(day) { days.append(day) }
            var session = ""
            for node in container.all("session-header", "event") {
                if node.classes.contains("session-header") {
                    session = node.all("session-title").first?.text ?? node.text
                    continue
                }
                let time = node.all("event-time").first?.text ?? ""
                let own = node.all("event-title").first?.text ?? ""
                let title = (own.isEmpty ? session : own).replacing(/(?i)\s*\[Video\]\s*$/, with: "")
                for (index, link) in node.links.enumerated() {
                    guard let video = EpisodeIndex.video(link.address), !rows.contains(where: { $0.video == video }) else { continue }
                    let speaker = link.parents.first { $0.classes.contains("speaker") }
                    let names = (speaker ?? node).all("speaker-name").map(\.text)
                    rows.append(([days.firstIndex(of: day)!, Self.minutes(time), track, index], video,
                                 .init(order: 0, day: day, time: time, track: name, title: title, speaker: names.joined(separator: "、"))))
                }
            }
        }
        if rows.isEmpty {
            // Any other page still tells the order in which it lists its videos.
            for link in root.links {
                guard let video = EpisodeIndex.video(link.address), !rows.contains(where: { $0.video == video }) else { continue }
                rows.append(([rows.count], video, .init(order: 0, title: link.text)))
            }
        }
        for (order, row) in rows.sorted(by: { $0.key.lexicographicallyPrecedes($1.key) }).enumerated() {
            var place = row.place
            place.order = order + 1
            places[row.video] = place
        }
    }

    /// Minutes since midnight. A time that cannot be read comes last on its day.
    static func minutes(_ text: String) -> Int {
        guard let match = text.firstMatch(of: /(\d{1,2}):(\d{2})\s*([AaPp][Mm])?/), var hour = Int(match.1), let minute = Int(match.2) else { return 1440 }
        if let half = match.3?.lowercased() {
            if half == "pm", hour != 12 { hour += 12 }
            if half == "am", hour == 12 { hour = 0 }
        }
        return hour * 60 + minute
    }

    // MARK: - Pages that carry their schedule in a script

    /// The one script of an `fnvirtual.app` page that holds its schedule.
    static func script(of page: String, at url: URL) -> URL? {
        guard url.host?.hasSuffix(".fnvirtual.app") == true else { return nil }
        for match in page.matches(of: /(?i)<script\b[^>]*?\bsrc\s*=\s*["']([^"']+)["']/) {
            guard let script = URL(string: String(match.1), relativeTo: url)?.absoluteURL, script.host == url.host, LocalTasks.valid(script),
                  script.path.wholeMatch(of: /\/app-[a-f0-9]+\.js/) != nil else { continue }
            return script
        }
        return nil
    }

    init(script: String) throws {
        struct Row { let start: Double, place: Place }
        var zone = TimeZone(identifier: "UTC")!, rows = [String: Row]()
        for literal in Self.literals(script) {
            guard let value = try? ForeignJSON.object(Data(literal.utf8)) else { continue }
            if let name = (value as? [String: Any])?["time_zone_id"] as? String {
                guard let found = TimeZone(identifier: name) else { throw LibraryWriter.Failure("无法识别议程的时区：" + name.prefix(60)) }
                zone = found
            }
            for event in value as? [[String: Any]] ?? [] {
                guard let title = event["title"] as? String, !title.isEmpty, let start = event["start_date"] as? Double,
                      let track = event["track"] as? [String: Any] else { continue }
                let speakers = (event["speakers"] as? [[String: Any]] ?? []).map { person in
                    [person["first_name"], person["last_name"]].compactMap { $0 as? String }.joined(separator: " ")
                }
                let id = event["id"].map { "\($0)" } ?? title + "\(start)"
                if rows[id] == nil {
                    rows[id] = Row(start: start, place: .init(order: 0, track: track["name"] as? String ?? "", title: title,
                                                              speaker: speakers.filter { !$0.isEmpty }.joined(separator: "、")))
                }
            }
        }
        guard !rows.isEmpty else { throw LibraryWriter.Failure("没有从这个议程页面读到议题。") }
        let day = DateFormatter(), time = DateFormatter()
        for (formatter, format) in [(day, "yyyy-MM-dd"), (time, "HH:mm")] {
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = zone
            formatter.dateFormat = format
        }
        sessions = rows.sorted { ($0.value.start, $0.value.place.track, $0.key) < ($1.value.start, $1.value.place.track, $1.key) }
            .enumerated().map { index, row in
                var place = row.value.place
                let date = Date(timeIntervalSince1970: row.value.start)
                place.order = index + 1
                place.day = day.string(from: date)
                place.time = time.string(from: date)
                return place
            }
    }

    /// The texts inside `JSON.parse('…')`.
    static func literals(_ script: String) -> [String] {
        let marker = Array("JSON.parse('".utf16), units = Array(script.utf16)
        var result = [String](), index = 0
        while index + marker.count < units.count {
            guard units[index] == marker[0], units[index..<(index + marker.count)].elementsEqual(marker) else { index += 1; continue }
            index += marker.count
            var text = [UInt16]()
            while index < units.count, units[index] != 39 {
                guard units[index] == 92, index + 1 < units.count else { text.append(units[index]); index += 1; continue }
                let next = units[index + 1]
                index += 2
                func hex(_ count: Int) {
                    guard index + count <= units.count, let code = UInt16(String(decoding: units[index..<(index + count)], as: UTF16.self), radix: 16) else { return }
                    text.append(code)
                    index += count
                }
                switch next {
                case 110: text.append(10)
                case 114: text.append(13)
                case 116: text.append(9)
                case 98: text.append(8)
                case 102: text.append(12)
                case 117: hex(4)
                case 120: hex(2)
                default: text.append(next)
                }
            }
            result.append(String(decoding: text, as: UTF16.self))
        }
        return result
    }

    // MARK: - Titles

    /// Gives a video its session only when one title is clearly the closest.
    func placing(_ topics: [MeetingTopic]) -> [MeetingTopic] {
        let keys = sessions.map { Self.key($0.title) }
        var used = Set<Int>()
        return topics.map { topic in
            var topic = topic
            if let place = places[topic.id] { topic.place = place; return topic }
            let own = Self.key(topic.title)
            let ranked = keys.enumerated().map { (score: Self.score(own, $0.element), index: $0.offset) }.sorted { $0.score > $1.score }
            guard let best = ranked.first, best.score >= 0.9, ranked.count < 2 || best.score - ranked[1].score >= 0.06,
                  used.insert(best.index).inserted else { return topic }
            topic.place = sessions[best.index]
            return topic
        }
    }

    static func key(_ title: String) -> String {
        let text = DataCleanup.Escapes.entities(title).precomposedStringWithCompatibilityMapping.lowercased()
            .replacing(/^\s*\d{4,6}\s+/, with: "").replacing("&", with: " and ")
        return String(text.filter { $0.isLetter || $0.isNumber })
    }

    static func score(_ left: String, _ right: String) -> Double {
        if left.isEmpty || right.isEmpty { return 0 }
        if left == right { return 1 }
        let a = Array(left), b = Array(right)
        // YouTube cuts long titles.
        if min(a.count, b.count) >= 45, left.hasPrefix(right) || right.hasPrefix(left) { return 0.98 }
        let total = Double(a.count + b.count)
        guard 2 * Double(min(a.count, b.count)) / total >= 0.8 else { return 0 }
        var row = [Int](repeating: 0, count: b.count + 1)
        for x in a {
            var corner = 0
            for j in b.indices {
                let above = row[j + 1]
                row[j + 1] = x == b[j] ? corner + 1 : max(above, row[j])
                corner = above
            }
        }
        return 2 * Double(row[b.count]) / total
    }
}

/// Just enough of a page to find elements by class. It never fails, a broken page only yields less.
struct MeetingPage {
    final class Node {
        let name: String, classes: Set<String>, address: String
        private(set) weak var parent: Node?
        private(set) var children = [Node]()
        fileprivate var words = ""

        init(_ name: String, classes: Set<String> = [], address: String = "", words: String = "") {
            self.name = name
            self.classes = classes
            self.address = address
            self.words = words
        }

        fileprivate func add(_ node: Node) { node.parent = self; children.append(node) }

        /// In the order of the page, without this one.
        var inside: [Node] {
            var result = [Node](), waiting = Array(children.reversed())
            while let node = waiting.popLast() { result.append(node); waiting += node.children.reversed() }
            return result
        }
        func all(_ names: String...) -> [Node] { inside.filter { !$0.classes.isDisjoint(with: names) } }
        var links: [Node] { inside.filter { $0.name == "a" && !$0.address.isEmpty } }
        var text: String {
            DataCleanup.Escapes.entities(([self] + inside).map(\.words).joined(separator: " ")).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        var parents: [Node] {
            var result = [Node](), node = parent
            while let next = node { result.append(next); node = next.parent }
            return result
        }
    }

    let root = Node("")
    private static let empty: Set<String> = ["area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "source", "track", "wbr"]

    init(_ page: String) {
        let source = page.replacing(/(?is)<!--.*?-->|<(script|style|svg|noscript)\b.*?<\/\1\s*>/, with: " ")
        var open = [root], end = source.startIndex
        func words(_ range: Range<String.Index>) {
            let text = source[range]
            if text.contains(where: { !$0.isWhitespace }) { open.last?.add(Node("", words: String(text))) }
        }
        for tag in source.matches(of: /<(\/?)([a-zA-Z][a-zA-Z0-9-]*)((?:[^>"']|"[^"]*"|'[^']*')*)>/) {
            words(end..<tag.range.lowerBound)
            end = tag.range.upperBound
            let name = tag.2.lowercased()
            if !tag.1.isEmpty {
                if let index = open.lastIndex(where: { $0.name == name }), index > 0 { open.removeSubrange(index...) }
                continue
            }
            func value(_ key: String) -> String {
                for part in tag.3.matches(of: /([a-zA-Z-]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+))/) where part.1.lowercased() == key {
                    return String(part.2 ?? part.3 ?? part.4 ?? "")
                }
                return ""
            }
            let node = Node(name, classes: Set(value("class").split(whereSeparator: \.isWhitespace).map(String.init)),
                            address: name == "a" ? DataCleanup.Escapes.entities(value("href")) : "")
            open.last?.add(node)
            // Deep nesting only comes from tags that are never closed.
            if !Self.empty.contains(name), !tag.3.hasSuffix("/"), open.count < 400 { open.append(node) }
        }
        words(end..<source.endIndex)
    }
}

/// The recordings behind the links a person pastes.
struct MeetingSource: Sendable {
    var topics = [MeetingTopic]()
    var title = ""
    /// The channels of videos that were given one by one.
    var channels = Set<String>()
    /// Their channel, when they are all on one.
    var channel: String { channels.count == 1 ? channels.first ?? "" : "" }
    var brand: MeetingBrandSource?
    /// What could not be listed, in words for the person.
    var problems = [String]()

    /// Playlists and videos in the order of the text.
    static func links(_ text: String) -> [URL] {
        var seen = Set<String>()
        return addresses(text).compactMap { address in
            guard let url = recording(address) else { return nil }
            return seen.insert(url.absoluteString).inserted ? url : nil
        }
    }

    /// Addresses at YouTube that are neither a video nor a playlist, or were cut off.
    static func unread(_ text: String) -> [String] {
        addresses(text).filter { address in URL(string: address).map(YouTubeGate.handles) == true && recording(address) == nil }
    }

    /// Without the punctuation that ends the sentence.
    private static func addresses(_ text: String) -> [String] {
        text.matches(of: /https:\/\/[^\s<>"'（）()【】「」《》“”，。、；：！？]+/).map { String($0.0).replacing(/[.,;:!?]+$/, with: "") }
    }

    private static func recording(_ address: String) -> URL? {
        guard let url = URL(string: address), LocalTasks.valid(url), YouTubeGate.handles(url),
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        // A video opened from a playlist means the video.
        if let video = EpisodeIndex.video(url.absoluteString) {
            return URL(string: "https://www.youtube.com/watch?v=" + video)
        }
        if parts.path == "/playlist", let list = parts.queryItems?.first(where: { $0.name == "list" })?.value,
           list.wholeMatch(of: /[A-Za-z0-9_-]{10,80}/) != nil {
            return URL(string: "https://www.youtube.com/playlist?list=" + list)
        }
        return nil
    }

    static let limit = 500

    typealias List = @Sendable (URL) async throws -> Data

    static let list: List = { url in
        guard let binary = ["/opt/homebrew/bin/yt-dlp", "/usr/local/bin/yt-dlp"].first(where: FileManager.default.isExecutableFile) else {
            throw LibraryWriter.Failure("请先安装 yt-dlp，再读取会议视频。")
        }
        return try await Transcription.command(binary, ["--ignore-config", "--user-agent", "Spark/1.0", "--no-cache-dir", "--skip-download",
            "--flat-playlist", "--playlist-end", String(limit), "--dump-single-json", "--", url.absoluteString], timeout: 180, youtube: .playlist)
    }

    static func read(_ links: [URL], list: List = Self.list, progress: @MainActor @Sendable (String) -> Void = { _ in }) async throws -> MeetingSource {
        var result = MeetingSource()
        for (index, url) in links.enumerated() {
            try Task.checkCancellation()
            await progress("正在读取链接 \(index + 1) / \(links.count)")
            do {
                try result.add(await list(url), from: url)
            } catch {
                try Task.checkCancellation()
                if (error as? LibraryWriter.Failure)?.pauseYouTube == true || links.count == 1 { throw error }
                result.problems.append(url.absoluteString + " 没有读到：" + error.localizedDescription)
            }
        }
        return result
    }

    mutating func add(_ data: Data, from url: URL) throws {
        guard let object = try? ForeignJSON.object(data) as? [String: Any] else { throw LibraryWriter.Failure("没有读到视频列表。") }
        let entries = object["entries"] as? [[String: Any]]
        if entries != nil, title.isEmpty { title = object["title"] as? String ?? "" }
        if entries == nil {
            let name = (object["channel"] as? String ?? object["uploader"] as? String ?? "")
                .components(separatedBy: .newlines).joined(separator: " ")
            if !name.isEmpty { channels.insert(name) }
        }
        var hidden = 0
        for entry in entries ?? [object] {
            guard let id = entry["id"] as? String, EpisodeIndex.video(id) == id, let name = entry["title"] as? String, !name.isEmpty,
                  !["[Private video]", "[Deleted video]"].contains(name) else { hidden += 1; continue }
            guard !topics.contains(where: { $0.id == id }) else { continue }
            topics.append(.init(id: id, title: name.components(separatedBy: .newlines).joined(separator: " "), seconds: Int(entry["duration"] as? Double ?? 0)))
        }
        guard let entries else { return }
        let total = object["playlist_count"] as? Int ?? entries.count
        if total > entries.count, entries.count >= Self.limit { problems.append("播放列表有 \(total) 个视频，只列出前 \(Self.limit) 个。") }
        else if hidden + max(0, total - entries.count) > 0 { problems.append("播放列表里有 \(hidden + max(0, total - entries.count)) 个视频已删除或不公开，没有列出。") }
    }

    /// Adds order, time and speakers. Videos that only the page links to are added as well.
    mutating func arrange(_ url: URL, fetch: @Sendable (URL) async throws -> Data = LocalTasks.fetch) async throws {
        brand = nil
        guard LocalTasks.valid(url) else { throw LibraryWriter.Failure("议程地址须以 https:// 开头。") }
        func text(_ url: URL) async throws -> String {
            do { return String(decoding: try await fetch(url), as: UTF8.self) } catch {
                try Task.checkCancellation()
                throw LibraryWriter.Failure("议程页面读不出来。请在浏览器里打开它，把最后停下的地址填进来。")
            }
        }
        let page = try await text(url)
        brand = MeetingBrandSource(url: url, page: page)
        var agenda = MeetingAgenda(page: page)
        if let script = MeetingAgenda.script(of: page, at: url) { agenda = try MeetingAgenda(script: await text(script)) }
        for (id, place) in agenda.places.sorted(by: { $0.value.order < $1.value.order }) where !topics.contains(where: { $0.id == id }) {
            topics.append(.init(id: id, title: place.title.isEmpty ? "视频 " + id : place.title))
        }
        topics = agenda.placing(topics)
        let placed = topics.count { $0.place != nil }
        if placed == 0 { problems.append("议程页面里没有找到对应的视频，保留原来的顺序。") }
        else if placed < topics.count { problems.append("\(topics.count - placed) 个视频没有对上议程，排在最后。") }
        topics = topics.enumerated().sorted { ($0.element.place?.order ?? .max, $0.offset) < ($1.element.place?.order ?? .max, $1.offset) }.map(\.element)
    }
}
