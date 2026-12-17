import Foundation

struct EvidenceAnchor: Codable, Sendable {
    let digest:String
    let preview:String
    init?(_ item:Article,block:Int) {
        guard item.sections.indices.contains(block) else {return nil}
        let raw=item.sections[block]
        digest=LibraryWriter.hash(raw)
        preview=String(raw.prefix(140))
    }
    func locate(in item:Article) -> ReviewExtract? {
        let matches=item.sections.indices.filter {item.sections[$0].hasPrefix(preview) && LibraryWriter.hash(item.sections[$0])==digest}
        guard matches.count==1,let index=matches.first else {return nil}
        let part=item.parts.lastIndex(where:{$0.index<=index}) ?? 0
        guard item.documents.indices.contains(part) else {return nil}
        return ReviewExtract(part:part,text:item.sections[index],target:"evidence")
    }
}

enum ReviewReport {
    static func link(to path:String,from report:String) -> String {
        let allowed=CharacterSet.alphanumerics.union(CharacterSet(charactersIn:"-._~/"))
        let up=String(repeating:"../",count:max(0,report.split(separator:"/").count-1))
        return "[打开原文](<"+up+(path.addingPercentEncoding(withAllowedCharacters:allowed) ?? "")+">)"
    }

    @MainActor static func draft(_ items:[Article],workspace:Workspace,turn:ReviewTurn?,path:String) -> String {
        let index=Dictionary(uniqueKeysWithValues:items.map{($0.id,$0)})
        let ids=turn?.sources ?? items.map(\.id)
        let sections = ids.enumerated().map { n,id -> String in
            let heading="## [\(n+1)] "
            guard let item=index[id] else {return heading+"来源已不在当前资料库，待核对"}
            let notes=workspace.extracts(item).map {"> "+$0.text+"\n\n"+$0.comment}
            let citations=turn?.citations(n) ?? [(String(n+1),nil)]
            let source=citations.map { label,anchor in
                let position=anchor?.locate(in:item)
                if let anchor,position == nil { return "[\(label)] 原文位置待核对\n\n> "+anchor.preview }
                let part=position?.part ?? 0
                guard item.documents.indices.contains(part) else {return item.source}
                let quote=anchor.map{"\n\n> "+$0.preview} ?? ""
                return "[\(label)] "+link(to:item.documents[part].path,from:path)+quote
            }.joined(separator:"\n\n")
            return ([heading+item.title,item.summary]+notes+[source]).filter{!$0.isEmpty}.joined(separator:"\n\n")
        }
        return ([turn?.text ?? ""]+sections).filter{!$0.isEmpty}.joined(separator:"\n\n")
    }
}

struct BriefScope {
    let fresh:[Article]
    let items:[Article]
    init(_ pool:[Article],now:Date,calendar:Calendar = .current) {
        let updates=pool.filter { item in
            guard let date=item.modified else {return false}
            return date<=now && calendar.isDate(date,inSameDayAs:now)
        }
        fresh=updates
        items=Array(updates.prefix(3))
    }
}
