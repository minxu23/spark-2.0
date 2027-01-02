import SwiftUI

extension Article {
  var archiveStatus: String {
    switch meta.reportState.lowercased() {
    case "draft", "草稿": "草稿"
    case "complete", "completed", "final", "published", "已完成", "完成": "已完成"
    default: "未标注"
    }
  }
  var archiveDate: Date? { kind == "剪藏" ? meta.collected ?? modified : modified }
  var archiveGroup: String {
    switch kind {
    case "剪藏": return source
    case "简报":
      guard let d = archiveDate else { return "日期未知" }
      let c = Calendar.current.dateComponents([.year, .month], from: d)
      return String(format: "%04d 年 %02d 月", c.year ?? 0, c.month ?? 0)
    case "报告":
      return meta.reportType.isEmpty
        ? (meta.subject.isEmpty ? source : meta.subject) : meta.reportType
    default: return shelfSubject
    }
  }
}
extension ShelfPage {
  func archive(_ items: [Article], _ all: [Article]) -> some View {
    let label = ["剪藏": "来源", "简报": "月份", "报告": "报告类型"][kind] ?? "笔记主题"
    let sorted = items.sorted {
      ($0.archiveDate ?? .distantPast) > ($1.archiveDate ?? .distantPast)
    }
    let groups = Dictionary(grouping: all, by: \.archiveGroup)
    let names =
      kind == "简报"
      ? groups.keys.sorted(by: >)
      : groups.keys.sorted { (groups[$0]?.count ?? 0, $0) > (groups[$1]?.count ?? 0, $1) }
    let folding = ShelfTimeline.folded(sorted, sources: kind == "剪藏" ? foldedHere : [])
    let visible = Array(folding.rows.prefix(view.limit))
    let buckets = Dictionary(grouping: visible) { kind == "简报" ? $0.archiveGroup : kind }
    return columns {
      heading(view.group.isEmpty ? kind : view.group, "\(sorted.count) 篇") {
        monthMenu(all)
        if kind == "报告" { choice("全部状态", ["草稿", "已完成", "未标注"], \.reportState) }
        if kind == "随手记" && ws.isLocal { link("新建笔记") { ws.tools("随手记") } }
      }
      if !view.source.isEmpty || !view.month.isEmpty {
        HStack {
          if !view.source.isEmpty { chip(view.source) { change { $0.source = "" } } }
          if !view.month.isEmpty { chip(ShelfTimeline.title(view.month) + "起") { change { $0.month = "" } } }
        }.padding(.top, 12)
      }
      ForEach(buckets.keys.sorted(by: >), id: \.self) { key in
        if kind == "简报" { Text(key).font(.headline).padding(.top, 24) }
        ForEach(buckets[key] ?? []) { x in
          if let count = folding.counts[x.source] { foldedRow(x, count: count).id(x.id) }
          else { ArchiveRow(ws: ws, x: x).id(x.id) }
          rule
        }
      }
      more(folding.rows.count, "篇")
    } rail: {
      heading(label) { EmptyView() }.padding(.bottom, 14)
      railItem("全部" + kind, all.count, on: view.group.isEmpty) { change { $0.group = "" } }
      ForEach(names, id: \.self) { n in
        railItem(n, groups[n]?.count ?? 0, on: view.group == n) { change { $0.group = n } }
      }
    }
  }
}

private struct ArchiveRow: View {
  let ws: Workspace
  let x: Article
  @Environment(ReaderPreferences.self) var prefs
  @State private var hover = false
  var body: some View {
    HStack(spacing: 16) {
      Button {
        ws.open(x)
      } label: {
        HStack(alignment: .top, spacing: 18) {
          if x.kind == "简报", let date = x.archiveDate {
            Text(String(format: "%02d", Calendar.current.component(.day, from: date)))
              .font(.custom("Georgia", size: 25)).foregroundStyle(prefs.accent).frame(width: 38)
          }
          VStack(alignment: .leading, spacing: 6) {
            HStack {
              Text(x.kind == "简报" ? x.source : x.archiveGroup).lineLimit(1)
              if x.kind == "报告" { Text(x.archiveStatus).foregroundStyle(prefs.accent) }
              Spacer()
              if let d = x.archiveDate {
                Text(d.formatted(date: .numeric, time: .omitted)).fixedSize()
              }
            }.font(.system(size: 12)).foregroundStyle(Theme.muted)
            Text(x.title).font(.system(size: 17, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
            Text(x.kind == "随手记" ? x.sections.first ?? x.summary : x.summary)
              .font(.system(size: 14)).lineSpacing(4).foregroundStyle(Theme.muted).lineLimit(2)
          }.frame(maxWidth: .infinity, alignment: .leading)
        }.multilineTextAlignment(.leading).contentShape(Rectangle())
      }
      MaterialButton(workspace: ws, article: x)
    }.padding(.vertical, 16).padding(.horizontal, 12)
      .background(hover ? Theme.sidebar : Color.clear, in: .rect(cornerRadius: 6))
      .padding(.horizontal, -12).onHover { hover = $0 }
      .contextMenu {
        ShelfFlags(ws: ws, x: x)
        FoldMenu(ws: ws, x: x)
      }
  }
}

struct ShareArticleButton: View {
    let ws: Workspace
    let x: Article
    var body: some View {
        if ws.canShare(x) {
            Button("分享…", systemImage: "square.and.arrow.up") { ws.share(x) }
                .publicSceneIdentifier("article.share", label: "分享")
        }
    }
}

struct ShelfFlags: View {
    let ws: Workspace
    let x: Article
    var body: some View {
        Button(ws.stars.contains(x.id) ? "取消星标" : "加星标") { ws.toggleFlag(x, star: true) }
        Button(ws.later.contains(x.id) ? "移出稍后再读" : "稍后再读") { ws.toggleFlag(x, star: false) }
        if ws.isLocal { Button("加入研究项目…") { ws.research.capture = .init(articles: [x]) } }
        ShareArticleButton(ws: ws, x: x)
        TrashArticleButton(ws: ws, x: x)
    }
}
