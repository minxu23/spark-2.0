import SwiftUI

@MainActor
struct PodcastDirectoryDrawer: View {
    let ws: Workspace

    @State private var query = ""
    @State private var topic = ""

    var body: some View {
        let episodes = ws.categoryItems.filter { !$0.isRoundup && !$0.isShowSummary }
        let groups = Dictionary(grouping: episodes, by: \.showName)
        let topics = Set(episodes.map(\.shelfSubject)).sorted(by: namePrecedes)
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let names = groups.keys.filter { name in
            guard !name.isEmpty, let entries = groups[name] else { return false }
            let nameMatches = term.isEmpty || name.localizedStandardContains(term)
            return entries.contains {
                (topic.isEmpty || $0.shelfSubject == topic) && (nameMatches || $0.shelfMatch(term))
            }
        }.sorted(by: namePrecedes)

        VStack(alignment: .leading, spacing: 0) {
            header
            Rectangle().fill(Theme.rule).frame(height: 1)
            filters(topics: topics, count: names.count)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(names, id: \.self) { name in
                        if let entries = groups[name] {
                            row(name, episodes: entries)
                        }
                    }
                    if names.isEmpty {
                        Text("没有匹配的节目")
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.muted)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 28)
                    }
                }
                .padding(.bottom, 12)
            }
        }
        .padding(.horizontal, 18)
        .frame(width: 340)
        .frame(maxHeight: .infinity, alignment: .top)
        .foregroundStyle(Theme.ink)
        .tint(Theme.accent)
        .background(Theme.paper, in: .rect(cornerRadius: 16))
        .clipShape(.rect(cornerRadius: 16))
        .shadow(color: .black.opacity(0.18), radius: 20, x: -6)
        .onExitCommand(perform: close)
    }

    private var header: some View {
        HStack {
            Text("节目目录").font(.headline).accessibilityAddTraits(.isHeader)
            Spacer()
            Button("关闭节目目录", systemImage: "xmark", action: close)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .frame(width: 32, height: 32)
                .help("关闭（Esc）")
                .keyboardShortcut(.cancelAction)
        }
        .frame(height: 54)
    }

    private func filters(topics: [String], count: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("我的节目").font(.system(size: 18, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Text("\(count) 档").font(.system(size: 12)).foregroundStyle(Theme.muted)
            }

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.muted)
                    .accessibilityHidden(true)
                TextField("搜索节目或单集", text: $query)
                    .textFieldStyle(.plain)
                    .onKeyPress(.escape) {
                        close()
                        return .handled
                    }
            }
            .font(.system(size: 13))
            .padding(.horizontal, 10)
            .frame(height: 33)
            .background(Theme.soft, in: .rect(cornerRadius: 8))

            HStack {
                MediaShelfFilter(field: .topic, values: topics, selection: topic) { topic = $0 }
                Spacer()
                Text("已固定 \(ws.catalog.shows.count)/4")
                    .font(.system(size: 12)).foregroundStyle(Theme.muted)
            }

            Button {
                query = ""
                topic = ""
            } label: {
                Label("全部节目", systemImage: "square.grid.2x2")
                    .font(.system(size: 13))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 6)
                    .frame(height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(query.isEmpty && topic.isEmpty ? .isSelected : [])
        }
        .padding(.top, 15)
        .padding(.bottom, 4)
    }

    private func row(_ name: String, episodes: [Article]) -> some View {
        let pinned = ws.catalog.shows.contains(name)
        let canPin = pinned || ws.catalog.shows.count < 4
        let action = pinned ? "取消固定" : "固定节目"
        let count = "\(episodes.count) 期"
        return HStack(spacing: 4) {
            Button {
                close()
                ws.catalog.drill(name, workspace: ws)
            } label: {
                HStack(spacing: 11) {
                    ShowArt(ws: ws, name: name, episodes: episodes)
                        .frame(width: 32, height: 32)
                        .accessibilityHidden(true)
                    Text(name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(count).font(.system(size: 12)).foregroundStyle(Theme.muted)
                        .monospacedDigit()
                }
                .padding(.horizontal, 6)
                .frame(height: 46)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(name)
            .accessibilityLabel(name)
            .accessibilityValue(count)

            Button {
                ws.catalog.pin(name, podcast: true)
            } label: {
                Image(systemName: pinned ? "pin.fill" : "pin")
                    .font(.system(size: 12))
                    .foregroundStyle(pinned ? Theme.accent : Theme.muted)
                    .opacity(canPin ? 1 : 0.4)
                    .frame(width: 28, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canPin)
            .help(canPin ? action : "最多固定 4 档节目")
            .accessibilityLabel("\(action) \(name)")
        }
    }

    private func namePrecedes(_ lhs: String, _ rhs: String) -> Bool {
        let order = lhs.localizedStandardCompare(rhs)
        return order == .orderedSame ? lhs < rhs : order == .orderedAscending
    }

    private func close() {
        ws.catalog.directory = false
    }
}
