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
            let clean = raw.replacing(token, with: " ").trimmingCharacters(in: CharacterSet(charactersIn: " ·-_/()（）"))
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
    var color:Color {
        let colors:[UInt32] = [0x315867,0x814A3D,0x315F52,0x66638A,0x4A474B,0xA9582D,0x40506A,0x39625E,0x774962,0x665D3B]
        let fixed = ["OCP":0,"All-In":1,"Agentic":2,"AI":3,"Frontier":4,"YC":5,"Mistral":6,"Open":7,"Design":8,"Future":9]
        let title = series
        let index = fixed[String(title.prefix { $0 != " " })] ?? title.utf8.reduce(0) { ($0*31 + Int($1)) % colors.count }
        let hex = colors[index]
        return Color(red:Double(hex>>16)/255,green:Double(hex>>8 & 255)/255,blue:Double(hex & 255)/255)
    }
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
                            RoundedRectangle(cornerRadius:8).fill(group.color).aspectRatio(0.87,contentMode:.fit)
                                .shadow(color:.black.opacity(0.08),radius:4,y:4)
                                .overlay {
                                    VStack(alignment:.leading) {
                                        Text(group.lines).font(.custom("Georgia-Bold",size:26))
                                            .lineLimit(3).minimumScaleFactor(0.48).multilineTextAlignment(.leading)
                                        Spacer(minLength:6)
                                        Text(group.year).font(.custom("Georgia-Bold",size:13)).tracking(1)
                                    }.frame(maxWidth:.infinity,alignment:.leading).padding(18).foregroundStyle(.white)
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
