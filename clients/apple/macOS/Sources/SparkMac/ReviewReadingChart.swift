import SwiftUI

struct ReviewReadingChart: View {
    let activity: ReviewReadingActivity
    let calendar: Calendar
    @Environment(ReaderPreferences.self) private var prefs
    private let weekdays = ["日", "一", "二", "三", "四", "五", "六"]

    var body: some View {
        let peak = max(1, activity.days.map(\.count).max() ?? 0)
        HStack(spacing: 8) {
            ForEach(activity.days) { day in
                let weekday = weekdays[calendar.component(.weekday, from: day.id) - 1]
                let today = day.id == activity.days.last?.id
                let label = "\(calendar.component(.month, from: day.id)) 月 \(calendar.component(.day, from: day.id)) 日，星期\(weekday)"
                VStack(spacing: 4) {
                    UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4)
                        .fill(prefs.signal.opacity(today ? 1 : 0.45))
                        .frame(height: 80 * CGFloat(day.count) / CGFloat(peak))
                        .frame(maxWidth: 25)
                        .frame(height: 80, alignment: .bottom)
                    Text(weekday).font(.caption)
                        .fontWeight(today ? .semibold : .regular)
                        .foregroundStyle(today ? prefs.accent : Theme.muted)
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .help("\(label) · \(day.count) 篇")
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(label)
                .accessibilityValue("\(day.count) 篇")
            }
        }
        .frame(maxWidth: 260)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("按最后阅读日期统计，每篇资料计一次")
    }
}
