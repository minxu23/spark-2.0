import Foundation
import SwiftUI
import SparkCore

/// An explicit local choice of baseline, separate from the immutable reports.
/// A user may restore a historical text even when it no longer supports the new
/// result. A revoked source never regains permission by restoring a version.
struct BrainEditions: View {
    let item:ResearchArchive
    let notes:[ResearchArchive]
    let folder:URL
    let permitted:(ResearchArchive)->Bool
    @State private var message = ""
    @State private var approved = false
    @State private var comparison = false

    struct Choice:Codable {
        let previous:UUID?
        let version:UUID
        let at:Date
    }
    nonisolated static func root(_ item:ResearchArchive, in notes:[ResearchArchive]) -> UUID? {
        var current = item, seen = Set<UUID>()
        while let parent = current.inputs?.parent, current.inputs?.branchReview == nil {
            guard seen.insert(current.id).inserted,
                  let next = notes.first(where:{ $0.id == parent }) else { return nil }
            current = next
        }
        return current.id
    }
    private nonisolated static func key(_ root:UUID, folder:URL) -> String {
        "Spark.Brain.Edition."+ResearchArchive.fingerprint("library",[folder.path,root.uuidString])
    }
    nonisolated static func choices(_ root:UUID, folder:URL) throws -> [Choice] {
        guard let data = UserDefaults.standard.data(forKey:key(root,folder:folder)) else { return [] }
        return try JSONDecoder().decode([Choice].self,from:data)
    }
    nonisolated static func baselines(_ notes:[ResearchArchive], folder:URL) throws -> [ResearchArchive] {
        var result = [ResearchArchive]()
        for item in notes where item.discovers && (item.inputs?.parent == nil || item.inputs?.branchReview != nil) {
            guard let id = try choices(item.id,folder:folder).last?.version else { continue }
            guard let picked = notes.first(where:{ $0.id == id }),root(picked,in:notes) == item.id,
                  picked.versions?.current?.status == .published else {
                throw ResearchFailure("确认版本不在本机，请先恢复研究档案。")
            }
            result.append(picked)
        }
        return result
    }
    var body:some View {
        if let root = Self.root(item,in:notes), let choices = try? Self.choices(root,folder:folder) {
            let active = choices.last?.version
            if active == item.id {
                Text("当前跟踪基准").font(.callout)
            } else if active == nil {
                if item.versions?.current?.status == .published {
                    Button("确认作为跟踪基准") { choose(root,expected:nil) }
                } else { Text("正式报告经确认后才能用于跟踪。").foregroundStyle(.secondary) }
            } else if let from = notes.first(where:{ $0.id == active }) {
                let restore = choices.contains { $0.previous == item.id }
                DisclosureGroup("与跟踪基准对照",isExpanded:$comparison) {
                    if comparison && (!permitted(from) || !permitted(item)) {
                        Text("资料或权限已变化，请核对来源后再比较。")
                    } else if comparison {
                        Text("上次确认 · "+from.created.formatted()).font(.headline)
                        Text(verbatim:ResearchDialogue.Page.summary.text(in:from.markdown))
                        Text("当前查看 · "+item.created.formatted()).font(.headline)
                        Text(verbatim:ResearchDialogue.Page.summary.text(in:item.markdown))
                        Button(restore ? "恢复此基准" : "确认采用此版") { approved = true }
                            .disabled(item.versions?.current?.status != .published)
                            .confirmationDialog("下次从此版本检查变化，其他稿件继续保留。",isPresented:$approved) {
                                Button("确认") { choose(root,expected:active) }
                                Button("取消",role:.cancel) {}
                            }
                    }
                }
            }
            if !message.isEmpty { Text(message) }
        }
    }
    private func choose(_ root:UUID, expected:UUID?) {
        do {
            var history = try Self.choices(root,folder:folder)
            guard history.last?.version == expected, permitted(item),
                  item.versions?.current?.status == .published,
                  let latest = try ResearchArchive.load(in:folder).first(where:{ $0.id == item.id }),
                  latest.versions?.current?.status == .published, latest.markdown == item.markdown, latest.reviews.map(\.id) == item.reviews.map(\.id),
                  latest.originReviews == item.originReviews else { throw LibraryIssue.changed }
            history.append(.init(previous:expected,version:item.id,at:.now))
            UserDefaults.standard.set(try JSONEncoder().encode(history),forKey:Self.key(root,folder:folder))
            message = "已更新本机跟踪基准。"
            comparison = false
        } catch { message = "未改动基准，请检查原件权限和版本后重新打开档案。" }
    }
}
