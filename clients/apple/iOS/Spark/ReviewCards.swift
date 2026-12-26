import SparkCore
import SparkMobile
import SwiftUI

/// 「读书笔记」 and 「复盘报告」, two alike at the bottom of 「复盘」: a name and one line under it.
struct ReviewCards: View {
    let connection: Connection
    let open: (ReviewChoice) -> Void
    @Environment(MobileSession.self) private var session
    @Environment(\.dynamicTypeSize) private var size
    /// The note written last, and without one the title of the article marked last.
    @State private var latest: String?

    var body: some View {
        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
            card("读书笔记", connection.count(of: ShelfFilter(list: .notes)).map { "\($0.words)篇" }, latest, .notes)
            card("复盘报告", reports, connection.reports.items.first?.title, .reports)
        }
        .task(id: connection.stamp) {
            // Not with every letter of a note.
            if latest != nil, (try? await Task.sleep(for: .milliseconds(500))) == nil { return }
            await connection.facets.load()
            if !connection.reports.loaded { await connection.reports.reload() }
            guard let all = await connection.articleNotes(), !Task.isCancelled else { return }
            latest = all.lastSaid?.note ?? all.first?.title
        }
    }

    /// A report that is being written comes first, then those of the last days that were not opened yet.
    private var reports: String? {
        if session.episodes?.jobs.contains(where: { $0.isReview && $0.isOpen }) == true { return "生成中" }
        let fresh = connection.freshReports
        if fresh > 0 { return "\(fresh.words)篇新" }
        return connection.count(of: ShelfFilter(category: "报告")).map { "\($0.words)篇" }
    }

    private func card(_ name: String, _ count: String?, _ last: String?, _ choice: ReviewChoice) -> some View {
        Button { open(choice) } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(name).lettered(.tile).foregroundStyle(Color.tone(.ink)).lineLimit(1).layoutPriority(1)
                    Spacer(minLength: 0)
                    Text(count ?? " ").lettered(.meta).foregroundStyle(Color.tone(.muted)).monospacedDigit().lineLimit(1)
                }
                Text(simplified: last?.replacing("\n", with: " ") ?? " ").lettered(.cardLine).foregroundStyle(Color.tone(.ink)).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 14)
            .background(Color.tone(.soft), in: .rect(cornerRadius: 18, style: .continuous)).contentShape(.rect)
        }
        // Two buttons in one row of a list would otherwise be pressed together.
        .buttonStyle(.plain)
    }
}

/// The two buttons under the blue where there is research: 「读书笔记」 and 「复盘报告」, each with its number.
struct ReviewDoors: View {
    let connection: Connection
    let open: (ReviewChoice) -> Void
    @Environment(MobileSession.self) private var session
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
            door("读书笔记", "Notes", connection.count(of: ShelfFilter(list: .notes))?.formatted(), isNew: false, .notes)
            reportsDoor
        }
        .task(id: connection.stamp) {
            await connection.facets.load()
            if !connection.reports.loaded { await connection.reports.reload() }
        }
    }

    /// A report that is being written comes first, then those of the last days that were not opened yet.
    private var reportsDoor: some View {
        let words: String?, isNew: Bool
        if session.episodes?.jobs.contains(where: { $0.isReview && $0.isOpen }) == true { (words, isNew) = ("生成中", true) } else {
            let fresh = connection.freshReports
            (words, isNew) = fresh > 0 ? ("\(fresh.formatted())篇新", true) : (connection.count(of: ShelfFilter(category: "报告"))?.formatted(), false)
        }
        return door("复盘报告", "Report", words, isNew: isNew, .reports)
    }

    private func door(_ name: String, _ icon: String, _ count: String?, isNew: Bool, _ choice: ReviewChoice) -> some View {
        Button { open(choice) } label: {
            HStack(spacing: 9) {
                Image(icon).renderingMode(.template).resizable().scaledToFit().frame(width: 20, height: 20).foregroundStyle(Color.tone(.accent)).accessibilityHidden(true)
                Text(name).lettered(.tag).fontWeight(.semibold).foregroundStyle(Color.tone(.ink)).lineLimit(1).minimumScaleFactor(0.7).layoutPriority(1)
                // The number is never cut off; on a narrow button the name gets smaller first.
                Text(count ?? "").lettered(.tally).fontWeight(isNew ? .semibold : nil).foregroundStyle(Color.tone(isNew ? .accent : .muted))
                    .monospacedDigit().fixedSize().frame(maxWidth: .infinity, alignment: .trailing)
            }
            .padding(.horizontal, 15).frame(maxWidth: .infinity, minHeight: 54)
            .background(Color.tone(.soft), in: .rect(cornerRadius: 16, style: .continuous)).contentShape(.rect)
        }
        // Two buttons in one row of a list would otherwise be pressed together.
        .buttonStyle(.plain)
    }
}

extension Connection {
    /// The reports of the last days that were not opened yet.
    var freshReports: Int {
        let lately = Int(Date().timeIntervalSince1970) - 7 * 86_400
        return reports.items.count { $0.updated >= lately && merged($0).read != true }
    }
}
