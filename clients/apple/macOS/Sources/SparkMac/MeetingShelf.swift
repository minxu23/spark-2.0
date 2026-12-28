import SwiftUI

struct Meeting: Identifiable {
    let id: String
    let articles: [Article]
    struct Classification {
        let name: String
        let series: String
        let year: String
        let track: String

        init(_ article: Article) {
            // Legacy imports may keep only the track in source.
            func folders(_ path: String, file: Bool) -> [String]? {
                var parts = path.split(separator: "/").map(String.init)
                if file && !parts.isEmpty { parts.removeLast() }
                guard let root = parts.firstIndex(of: "会议") else { return nil }
                var result = Array(parts.dropFirst(root + 1))
                if let last = result.last, ["speech", "transcripts"].contains(last) { result.removeLast() }
                return result.isEmpty ? nil : result
            }
            let local = article.id.hasPrefix("local:") ? String(article.id.dropFirst(6)) : article.id
            var parts = article.documents.lazy.compactMap { folders($0.path, file: true) }.first
                ?? folders(local, file: true) ?? folders(article.source, file: false) ?? [article.source]
            let yearOnly = /(?:19|20)[0-9]{2}年?/
            var raw = parts.removeFirst()
            var directoryYear = ""
            if raw.wholeMatch(of: yearOnly) != nil && !parts.isEmpty {
                directoryYear = String(raw.prefix(4))
                raw = parts.removeFirst()
            } else if let next = parts.first, next.wholeMatch(of: yearOnly) != nil {
                directoryYear = String(parts.removeFirst().prefix(4))
            }
            let token = /(?:^|[ _·(（-])((?:19|20)[0-9]{2})年?(?![0-9])/
            let embedded = raw.firstMatch(of: token)
            // Strip the year and empty delimiters, never the closing bracket of a real acronym.
            let clean = raw.replacing(/[(（](?:19|20)[0-9]{2}年?[)）]/, with: " ")
                .replacing(token, with: " ")
                .trimmingCharacters(in: CharacterSet(charactersIn: " ·-_/"))
            year = embedded.map { String($0.1) } ?? (directoryYear.isEmpty ? article.meta.year : directoryYear)
            name = directoryYear.isEmpty || embedded != nil ? raw : raw + " " + directoryYear
            track = parts.first ?? ""
            let declared = article.meta.series
            series = declared.isEmpty || parts.contains(declared) || declared == raw
                ? (clean.isEmpty ? raw : clean) : declared
        }
    }

    static func name(_ article: Article) -> String { article.edition }
    static func grouped(_ items:[Article]) -> [Meeting] {
        let groups = Dictionary(grouping:items.filter { $0.kind == "会议" },by:name)
        var seen = Set<String>()
        return items.compactMap {
            guard $0.kind == "会议" else { return nil }
            let id = name($0)
            guard seen.insert(id).inserted else { return nil }
            return Meeting(id:id,articles:groups[id] ?? [])
        }
    }
    var year: String { articles.first?.eventYear ?? "" }
    private var series: String { articles.first?.seriesName ?? id }
    var lines: String {
        let words = series.split(separator: " ", maxSplits: 2)
        return words.isEmpty ? series : words.joined(separator: "\n")
    }
    static let coverPalette = MeetingArtwork.coverPalette
    static func approvedRGB(_ title: String) -> UInt32? { MeetingArtwork.approvedRGB(title) }
    static func coverRGB(_ title: String) -> UInt32 { MeetingArtwork.coverRGB(title) }
}

struct MeetingShelf: View {
    let items:[Article]
    let select:(String)->Void
    var body:some View {
        let groups = Meeting.grouped(items)
        if groups.isEmpty { ContentUnavailableView("没有匹配的会议",systemImage:"books.vertical") }
        ScrollView {
            LazyVGrid(columns:[GridItem(.adaptive(minimum:145,maximum:200),spacing:20)],alignment:.leading,spacing:27) {
                ForEach(groups) { group in
                    Button { select(group.id) } label: {
                        VStack(alignment:.leading,spacing:10) {
                            if let item = group.articles.first {
                                MeetingCover(item: item, title: MeetingCoverName.automatic(item.seriesName))
                            }
                            HStack(spacing:7) {
                                Text("\(group.articles.count) 篇资料")
                                Image(systemName:"chevron.right").imageScale(.small)
                            }.font(.system(size:12)).foregroundStyle(Theme.muted)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).help(group.id)
                }
            }.padding(.vertical,6)
        }.scrollIndicators(.never)
    }
}
