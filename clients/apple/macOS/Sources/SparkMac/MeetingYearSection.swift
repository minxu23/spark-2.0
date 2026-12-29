import SwiftUI

struct MeetingYearSection: View {
    let page: ShelfPage
    let year: String
    let matches: [Article]
    let grid: Bool
    let index: MeetingIndex

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                Text(year.isEmpty ? "年份未知" : year + " 年").font(.system(size: 18, weight: .bold))
                Text("\(matches.count) 场").font(.caption).foregroundStyle(Theme.muted)
            }.padding(.bottom, grid ? 18 : 8)
            if grid {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 138, maximum: 178), spacing: 20)],
                          alignment: .leading, spacing: 24) {
                    ForEach(matches) { item in page.meetingTile(item, index) }
                }.scrollTargetLayout()
            } else {
                ForEach(matches) { item in
                    Button { page.openMeeting(item.edition) } label: {
                        HStack(spacing: 14) {
                            Text(MeetingIndex.title(item)).font(.system(size: 16, weight: .semibold)).lineLimit(2)
                            Spacer()
                            if page.width > 740 {
                                Text(index.subject(item)).lineLimit(1).frame(width: 160, alignment: .leading)
                            }
                            Text(index.caption(item)).foregroundStyle(Theme.muted).fixedSize()
                        }.frame(minHeight: 56).contentShape(Rectangle())
                    }.help(item.edition)
                    page.rule
                }
            }
            Color.clear.frame(height: 32)
        }
    }
}
