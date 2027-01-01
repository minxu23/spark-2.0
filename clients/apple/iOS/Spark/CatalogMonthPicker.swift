import SparkMobile
import SwiftUI

struct CatalogMonthPicker: View {
    let counts: [Int: Int]
    let current: Int?
    let select: (Int?) -> Void
    let cancel: () -> Void

    @Environment(\.locale) private var locale
    @ScaledMetric(relativeTo: .subheadline) private var minimumYearWidth: CGFloat = 56
    @ScaledMetric(relativeTo: .subheadline) private var minimumMonthWidth: CGFloat = 82
    @State private var pickedYear: Int? = nil

    var body: some View {
        let years = availableYears
        let visibleYear = [pickedYear, current.map { $0 / 100 }]
            .compactMap { $0 }
            .first { years.contains($0) } ?? years.first

        GeometryReader { geometry in
            let horizontalInset: CGFloat = 24
            let maximumWidth: CGFloat = 520
            let width = min(geometry.size.width, maximumWidth) - 2 * horizontalInset

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    header
                    if let visibleYear {
                        LazyVGrid(columns: columns(upTo: 4, width: width, minimum: minimumYearWidth), spacing: 4) {
                            ForEach(years, id: \.self) { year in
                                yearButton(year, selected: year == visibleYear)
                            }
                        }
                        rule
                        LazyVGrid(columns: columns(upTo: 3, width: width, minimum: minimumMonthWidth), spacing: 6) {
                            ForEach(1...12, id: \.self) { month in
                                monthButton(year: visibleYear, month: month)
                            }
                        }
                    } else {
                        Text(verbatim: words("暂无可定位的资料", "No items to locate"))
                            .font(.subheadline)
                            .foregroundStyle(Color.tone(.muted))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    rule
                    Button { select(nil) } label: {
                        Text(verbatim: words("回到最新", "Back to latest"))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.tone(.accent))
                    .accessibilityIdentifier("catalog.latest")
                }
                .padding(.horizontal, horizontalInset)
                .padding(.top, 16)
                .padding(.bottom, 8)
                .frame(maxWidth: maximumWidth)
                .frame(maxWidth: .infinity)
            }
        }
        .background { Color.tone(.paper).ignoresSafeArea() }
    }

    private var availableYears: [Int] {
        let years = counts.compactMap { key, count -> Int? in
            let year = key / 100
            guard year > 0, (1...12).contains(key % 100), count > 0 else { return nil }
            return year
        }
        return Set(years).sorted(by: >)
    }

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                title
                Spacer(minLength: 0)
                cancelButton
            }
            VStack(alignment: .leading, spacing: 4) {
                title
                cancelButton
            }
        }
    }

    private var title: some View {
        Text(verbatim: words("按年月定位", "Jump to month"))
            .font(.title3.weight(.semibold))
            .foregroundStyle(Color.tone(.ink))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    private var cancelButton: some View {
        Button(action: cancel) {
            Text(verbatim: words("取消", "Cancel"))
                .font(.subheadline.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.tone(.accent))
    }

    private var rule: some View {
        Rectangle()
            .fill(Color.tone(.rule))
            .frame(height: 1)
            .accessibilityHidden(true)
    }

    private func columns(upTo maximum: Int, width: CGFloat, minimum: CGFloat) -> [GridItem] {
        let spacing: CGFloat = 6
        let fittingCount = Int((max(0, width) + spacing) / (minimum + spacing))
        return Array(repeating: GridItem(.flexible(minimum: 0), spacing: spacing),
                     count: max(1, min(maximum, fittingCount)))
    }

    private func yearButton(_ year: Int, selected: Bool) -> some View {
        Button { pickedYear = year } label: {
            Text(verbatim: String(year))
                .font(.subheadline.weight(selected ? .semibold : .medium))
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(selected ? Color.tone(.signal).opacity(0.12) : .clear, in: Capsule())
                .overlay {
                    if selected {
                        Capsule()
                            .strokeBorder(Color.tone(.signal).opacity(0.35))
                            .allowsHitTesting(false)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.tone(selected ? .accent : .muted))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("catalog.year.\(year)")
    }

    private func monthButton(year: Int, month: Int) -> some View {
        let key = year * 100 + month
        let count = counts[key, default: 0]
        let enabled = count > 0
        let selected = enabled && key == current
        let label = words("\(month) 月", Self.englishCalendar.shortMonthSymbols[month - 1])
        let number = count.formatted(.number.locale(locale))
        let detail = words("\(number) 篇", count == 1 ? "\(number) item" : "\(number) items")

        return Button { select(key) } label: {
            VStack(spacing: 4) {
                Text(verbatim: label)
                    .font(.subheadline.weight(selected ? .semibold : .medium))
                    .foregroundStyle(Color.tone(selected ? .accent : .ink))
                Text(verbatim: enabled ? detail : "—")
                    .font(.caption.weight(selected ? .semibold : .regular))
                    .monospacedDigit()
                    .foregroundStyle(Color.tone(selected ? .accent : .muted))
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 4)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 64)
            .opacity(enabled ? 1 : 0.55)
            .background(selected ? Color.tone(.signal).opacity(0.12) : .clear,
                        in: RoundedRectangle(cornerRadius: 14))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(words("\(year) 年 \(month) 月", "\(Self.englishCalendar.monthSymbols[month - 1]) \(year)"))
        .accessibilityValue(enabled ? detail : words("无资料", "No items"))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("catalog.month.\(key)")
    }

    private static let englishCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US")
        return calendar
    }()

    private func words(_ zh: String, _ en: String) -> String {
        catalogWords(locale, zh, en)
    }
}
