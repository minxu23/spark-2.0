import Foundation
import SparkCore

/// Use only links with matching, reviewed versions. Sharing an origin never
/// certifies a second replication. A common sample is a dependency, not a vote.
enum BrainRelated {
    struct Match:Identifiable,Sendable {
        let id:String
        let origin:ResearchEvidence.Source
        let target:ResearchEvidence.Source
        let anchor:ResearchEvidence.Anchor
        let reason:String
    }

    static func relations(_ id:String, notes:[ResearchArchive]) -> [Match] {
        struct Row {
            let id:String
            let source:ResearchEvidence.Source
            let anchor:ResearchEvidence.Anchor
        }
        var links = [Row]()
        for note in notes {
            guard let graph = note.evidence, let ids = note.inputs?.ids else { continue }
            for a in graph.anchors where a.source > 0 && a.source <= ids.count && a.source <= graph.sources.count {
                let source = graph.sources[a.source-1]
                guard !source.restricted, !source.external, a.observation != nil else { continue }
                links.append(.init(id:ids[a.source-1],source:source,anchor:a))
            }
        }
        var result = [Match](), seen = Set<String>()
        for home in links where home.id == id {
            for row in links where row.id != id && !seen.contains(row.id) {
                let reason:String
                switch row.anchor.connection(to:home.anchor) {
                case .repeated: reason = "同一原始观测 · 不重复计证"
                case .sharedControl: reason = "不同观测共用样本或对照 · 需检查依赖"
                case .unresolved, .separateObservation: continue
                }
                seen.insert(row.id)
                result.append(.init(id:row.id,origin:home.source,target:row.source,anchor:row.anchor,reason:reason))
            }
        }
        return result
    }

    static func preview(_ match:Match, from id:String, location:LibraryLocation,
                        hidden:Set<String>) -> (article:Article,quote:String)? {
        func fetch(_ id:String, _ expected:ResearchEvidence.Source) -> Article? {
            guard !hidden.contains(id),let article = LocalLibrary.researchNote(id,at:location),
                  ContentRelations.isReadable(article) else { return nil }
            let material = ReviewScope.Material(article,localLibrary:true)
            guard !material.restricted,!material.withheld,material.permission == .modelAllowed,
                  material.evidenceSource == expected else { return nil }
            return article
        }
        guard fetch(id,match.origin) != nil,let target = fetch(match.id,match.target),
              match.anchor.matches(target.sections) else { return nil }
        let a = match.anchor
        let text = target.sections[a.paragraph-1].dropFirst(a.offset).prefix(a.length)
        return (target,String(text))
    }
}
