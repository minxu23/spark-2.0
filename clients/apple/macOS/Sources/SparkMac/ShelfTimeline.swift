import SwiftUI

/// 「按年月定位」 and 「折成一行」, as on the phone.
extension Article {
    /// The day by which its shelf is sorted.
    var shelfDate: Date? {
        switch kind {
        case "信息": meta.published ?? modified
        case "论文": meta.collected ?? modified
        default: archiveDate
        }
    }
    /// 「2026-03」. Nil for one without a date.
    var shelfMonth: String? {
        guard let date = shelfDate else { return nil }
        let parts = Calendar.current.dateComponents([.year, .month], from: date)
        return String(format: "%04d-%02d", parts.year ?? 0, parts.month ?? 0)
    }
}

enum ShelfTimeline {
    /// The months that hold something, newest first, with how many.
    static func months(_ items: [Article]) -> [(key: String, count: Int)] {
        Dictionary(grouping: items.compactMap(\.shelfMonth), by: \.self).map { ($0.key, $0.value.count) }.sorted { $0.key > $1.key }
    }

    static func title(_ key: String) -> String {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        return parts.count == 2 ? "\(parts[0])年\(parts[1])月" : key
    }

    /// Of a folded source only the first stays, and stands for all of them.
    static func folded(_ items: [Article], sources: Set<String>) -> (rows: [Article], counts: [String: Int]) {
        var counts = [String: Int]()
        let rows = items.filter { item in
            guard sources.contains(item.source) else { return true }
            counts[item.source, default: 0] += 1
            return counts[item.source] == 1
        }
        return (rows, counts)
    }
}

extension ShelfPage {
    /// The sources that are one row here. None while a source or a group is open, or something is searched for.
    var foldedHere: Set<String> {
        guard view.source.isEmpty, view.group.isEmpty, ws.shelfQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        return Set(ws.jobs?.organization.foldedSources ?? [])
    }

    @ViewBuilder func monthMenu(_ all: [Article]) -> some View {
        let months = ShelfTimeline.months(all)
        if months.count > 1 {
            Menu(view.month.isEmpty ? "定位月份" : ShelfTimeline.title(view.month)) {
                Button("回到最新") { change { $0.month = "" } }
                Divider()
                ForEach(months, id: \.key) { month in
                    Button("\(ShelfTimeline.title(month.key))（\(month.count)）") { change { $0.month = month.key } }
                }
            }
            .menuStyle(.borderlessButton).fixedSize().accessibilityIdentifier("shelf.month")
        }
    }

    func foldedRow(_ item: Article, count: Int) -> some View {
        Button { change { $0.source = item.source } } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(item.source).font(.system(size: 16, weight: .semibold)).lineLimit(1)
                Text(item.title).font(.system(size: 13.5)).foregroundStyle(Theme.muted).lineLimit(1)
                Label("来源 · \(count)篇", systemImage: "square.stack.3d.up").font(.system(size: 12)).foregroundStyle(Theme.muted)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 12).contentShape(Rectangle())
        }
        .contextMenu { FoldMenu(ws: ws, x: item) }
        .accessibilityHint("打开这个来源的全部文章")
    }
}

struct FoldMenu: View {
    let ws: Workspace
    let x: Article

    var body: some View {
        if let jobs = ws.jobs, x.kind == "信息" || x.kind == "剪藏", !x.source.isEmpty {
            let isFolded = jobs.organization.foldedSources?.contains(x.source) == true
            Button(isFolded ? "不再折成一行" : "把「\(x.source)」折成一行") {
                // Another window of the same library may have changed it since.
                var state = jobs.latestOrganization()
                state.setFolded(x.source, !isFolded)
                jobs.organization = state
            }
        }
    }
}
