import SparkCore
import SparkMobile
import SwiftUI

struct CatalogQuickFilters: View {
    let base: ShelfFilter
    let count: Int?
    let month: String?
    let select: (ShelfFilter) -> Void
    let locate, reset, advanced, focus, selectRows, done: () -> Void
    @Environment(\.locale) private var locale
    @Environment(\.sparkForm) private var form
    @Environment(\.dynamicTypeSize) private var typeSize

    private func words(_ zh: String, _ en: String) -> String { catalogWords(locale, zh, en) }

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                HStack {
                    Text(words("筛选与定位", "Filter and locate")).font(.headline)
                    Spacer()
                    Button(words("完成", "Done"), action: done).frame(minHeight: 44)
                }
                Rule()
                HStack {
                    Text(words("当前范围", "Scope"))
                    Spacer()
                    Text(base == ShelfFilter() ? words("全部", "All") : base.catalogTitle(locale))
                    if let count { Text(words("\(count.formatted()) 篇", count.formatted())) }
                }
                .foregroundStyle(Color.tone(.muted)).frame(minHeight: 32)
                let categories = [""] + CatalogShelf.categories.filter { $0 != "报告" }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 7), count: typeSize.isAccessibilitySize ? 2 : 4), spacing: 7) {
                    ForEach(categories, id: \.self) { category in
                        let filter = ShelfFilter(category: category)
                        let active = filter == base
                        Button { select(filter) } label: {
                            Text(category.isEmpty ? words("全部", "All") : filter.catalogTitle(locale))
                                .fontWeight(active ? .semibold : .regular)
                                .foregroundStyle(Color.tone(active ? .accent : .ink))
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .background(Color.tone(active ? .signal : .ink).opacity(active ? 0.11 : 0.045),
                                            in: RoundedRectangle(cornerRadius: 11))
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(active ? .isSelected : [])
                    }
                }.padding(.vertical, 8)
                Rule()
                if let month {
                    Button(action: locate) {
                        HStack {
                            Text(words("按年月定位", "Go to month")).foregroundStyle(Color.tone(.ink))
                            Spacer()
                            Text(verbatim: month).foregroundStyle(Color.tone(.accent))
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(Color.tone(.muted))
                        }.frame(minHeight: 44).contentShape(.rect)
                    }.accessibilityIdentifier("catalog.locate")
                    Rule()
                }
                HStack {
                    Button(words("重置筛选", "Reset"), action: reset).frame(minHeight: 44)
                    Spacer()
                    Button(words("更多筛选与排序", "More filters and sort"), action: advanced).frame(minHeight: 44)
                        .foregroundStyle(Color.tone(.accent))
                }
                if form == .phone {
                    Rule()
                    HStack {
                        Button(words("专注阅读", "Focus"), action: focus).frame(minHeight: 44)
                        Spacer()
                        Button(words("选材", "Select"), action: selectRows).frame(minWidth: 44, minHeight: 44)
                    }
                }
            }.font(.subheadline).padding(.horizontal, 24).padding(.vertical, 18)
                .frame(maxWidth: 520).frame(maxWidth: .infinity)
        }
        .tint(Color.tone(.accent)).foregroundStyle(Color.tone(.ink))
        .background(Color.tone(.paper))
        .presentationDetents([.height(form == .phone ? 448 : 394), .large])
        .presentationDragIndicator(.visible)
    }
}
