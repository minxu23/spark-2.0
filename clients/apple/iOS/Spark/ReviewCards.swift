import SparkCore
import SparkMobile
import SwiftUI

/// 「复盘报告」 and 「读书笔记」, two alike at the bottom of 「复盘」: a name and one line under it.
struct ReviewCards: View {
    let connection: Connection
    let open: (ReviewChoice) -> Void
    @Environment(MobileSession.self) private var session
    @Environment(\.dynamicTypeSize) private var size
    /// The note written last, and without one the title of the article marked last.
    @State private var latest: String?

    var body: some View {
        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
        layout {
            card("复盘报告", reports, .reports)
            card("读书笔记", notes, .notes)
        }
        .task(id: connection.stamp) {
            // Not with every letter of a note.
            if latest != nil, (try? await Task.sleep(for: .milliseconds(500))) == nil { return }
            await connection.facets.load()
            if !connection.reports.loaded { await connection.reports.reload() }
            guard let all = await connection.articleNotes(), !Task.isCancelled else { return }
            let said = all.flatMap(\.quotes).filter { !$0.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.max { $0.created < $1.created }
            latest = said?.note ?? all.first?.title
        }
    }

    /// A report that is being written comes first, then those of the last days that were not opened yet.
    private var reports: String {
        if session.episodes?.jobs.contains(where: { $0.isReview && $0.isOpen }) == true { return "生成中" }
        let lately = Int(Date().timeIntervalSince1970) - 7 * 86_400
        let fresh = connection.reports.items.count { $0.updated >= lately && connection.merged($0).read != true }
        if fresh > 0 { return "\(fresh.words) 篇新" }
        return line(connection.count(of: ShelfFilter(category: "报告")), connection.reports.items.first?.title)
    }

    private var notes: String { line(connection.count(of: ShelfFilter(list: .notes)), latest) }

    private func line(_ count: Int?, _ last: String?) -> String {
        guard let count else { return " " }
        return (["\(count.words) 篇"] + (count > 0 ? [last?.replacing("\n", with: " ")].compactMap { $0 } : [])).joined(separator: "，")
    }

    private func card(_ name: String, _ words: String, _ choice: ReviewChoice) -> some View {
        Button { open(choice) } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(name).lettered(.shelf).foregroundStyle(Color.tone(.ink)).lineLimit(1)
                Text(simplified: words).lettered(.meta).foregroundStyle(Color.tone(.muted)).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(14)
            .background(Color.tone(.soft), in: .rect(cornerRadius: 16)).contentShape(.rect)
        }
        // Two buttons in one row of a list would otherwise be pressed together.
        .buttonStyle(.plain)
    }
}
