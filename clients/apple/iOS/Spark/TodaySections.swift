import SparkCore
import SparkMobile
import SwiftUI

/// A copy installed with a free Apple account stops opening after seven days.
struct ExpiryNote: View {
    var body: some View {
        if Installation.endsSoon(Installation.expiry), let expiry = Installation.expiry {
            Note(text: "这个版本 \(expiry.formatted(.dateTime.month().day().hour().minute())) 后打不开。请接上 Mac 重新安装，不要先删除 App。").plainRow()
        }
    }
}

/// The brief and the place where reading stopped. Either one is left out when there is nothing to show.
struct TodaySections: View {
    let connection: Connection
    let marks: Bool
    let selection: ShelfItem.Key?

    var body: some View {
        if let problem = connection.brief.problem {
            Note(text: "今日简报没有读到。\(problem)", action: ("重试", { Task { await connection.brief.load() } })).plainRow()
        } else if let brief = connection.brief.value, !brief.items.isEmpty || brief.edition != nil {
            Section {
                ForEach([brief.edition].compactMap { $0 } + brief.items, id: \.key) { item in
                    ItemRow(item: connection.merged(item), style: .brief, selected: chosen(item.key)).itemRow(item.key, selected: chosen(item.key))
                        .modifier(ItemActions(connection: connection, item: connection.merged(item)))
                }
            } header: {
                SectionTitle("今日简报", detail: brief.items.isEmpty ? "" : "未读 \(brief.unread) 篇，选出 \(brief.items.count) 篇")
            }
        }
        if let resumed = connection.resumed {
            row(resumed.item.key, resumed.item.title, "这台设备上次读到这里，" + resumed.moved.formatted(.relative(presentation: .named)))
        } else if let activity = connection.stoppedElsewhere, let kind = ResourceKind(rawValue: activity.target.kind),
           let id = activity.target.id {
            row(ShelfItem.Key(kind: kind, id: id), activity.title, stopped(activity))
        }
    }

    private func row(_ key: ShelfItem.Key, _ title: String, _ detail: String) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 5) {
                Text(verbatim: title).font(.rowTitle).fontWeight(chosen(key) ? .bold : nil).foregroundStyle(Color.tone(.ink))
                Text(detail).font(.meta).foregroundStyle(Color.tone(.muted))
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
            .itemRow(key, selected: chosen(key))
        } header: {
            SectionTitle("继续阅读")
        }
    }

    private func chosen(_ key: ShelfItem.Key) -> Bool { marks && selection == key }

    private func stopped(_ activity: ContinuityActivity) -> String {
        let time = Date(timeIntervalSince1970: Double(activity.confirmedAt)).formatted(.relative(presentation: .named))
        let device = activity.deviceLabel.flatMap { $0.isEmpty ? nil : $0 }
        return (device.map { "在「\($0)」上读到这里，" } ?? "上次读到这里，") + time
    }
}

/// Notes were written while Spark said that they stay on this phone, so nothing leaves before the person agrees.
struct SyncQuestion: View {
    let connection: Connection

    var body: some View {
        if connection.sync.asks {
            VStack(alignment: .leading, spacing: 4) {
                Text("现在可以在你的设备之间同步").fontWeight(.semibold)
                Text("这台设备上有 \(connection.store.noted) 篇的划线和笔记。同步后会存到 \(connection.service.title)，用同一个账号的手机和平板都能接着读。电脑上能看到读后感和星标，暂时还不显示划线。其他成员看不到。")
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 24) {
                    Button("开始同步") { connection.sync.turn(true) }.fontWeight(.medium)
                    Button("只留在这台设备") { connection.sync.turn(false) }
                }
                .buttonStyle(RoomyButton())
            }
            .font(.callout).foregroundStyle(Color.tone(.ink))
            .frame(maxWidth: .infinity, alignment: .leading).padding(12)
            .background(Color.tone(.soft), in: RoundedRectangle(cornerRadius: 8))
            .plainRow()
        }
    }
}

struct SectionTitle: View {
    let title: String
    let detail: String
    @Environment(\.dynamicTypeSize) private var textSize

    init(_ title: String, detail: String = "") { (self.title, self.detail) = (title, detail) }

    var body: some View {
        let name = Text(title).font(.headline).foregroundStyle(Color.tone(.ink))
        let more = Text(detail).font(.meta).foregroundStyle(Color.tone(.muted))
        Group {
            if textSize.isAccessibilitySize, !detail.isEmpty {
                VStack(alignment: .leading) { name; more }
            } else {
                HStack(alignment: .firstTextBaseline) { name; Spacer(); more }
            }
        }
        .textCase(nil)
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
        .listRowInsets(EdgeInsets(top: 10, leading: 21, bottom: 6, trailing: 21))
    }
}

/// A title that opens and closes what stands under it.
struct FoldingTitle: View {
    let title, detail: String
    let isOpen: Bool
    let turn: () -> Void

    init(_ title: String, detail: String, isOpen: Bool, turn: @escaping () -> Void) { (self.title, self.detail, self.isOpen, self.turn) = (title, detail, isOpen, turn) }

    var body: some View {
        Button(action: turn) {
            HStack {
                SectionTitle(title, detail: detail)
                Image(systemName: "chevron.right").imageScale(.small).foregroundStyle(Color.tone(.muted))
                    .rotationEffect(.degrees(isOpen ? 90 : 0)).accessibilityHidden(true)
            }
            .frame(minHeight: 44).contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityValue(isOpen ? "已展开" : "已收起").accessibilityHint(isOpen ? "收起" : "展开")
        .listRowInsets(EdgeInsets(top: 0, leading: 21, bottom: 0, trailing: 21))
    }
}

/// Choices in one line that scrolls when the text is large.
struct Chips<Value: Hashable>: View {
    let choices: [(title: String, value: Value)]
    let chosen: Set<Value>
    let choose: (Value) -> Void

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(choices, id: \.value) { choice in
                    let on = chosen.contains(choice.value)
                    Button { choose(choice.value) } label: {
                        // Inside the button, so that a finger may land beside the word.
                        Text(choice.title)
                            .font(.callout.weight(on ? .semibold : .regular))
                            .foregroundStyle(Color.tone(on ? .accent : .ink))
                            .frame(minWidth: 32, minHeight: 44)
                            .overlay(alignment: .bottom) { if on { Color.tone(.signal).frame(height: 2).padding(.bottom, 5) } }
                            .padding(.horizontal, 6).contentShape(.rect)
                    }
                    // A row with several buttons would otherwise answer to every tap at once.
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .padding(.leading, -6)
        }
        .scrollIndicators(.hidden)
    }
}

struct CategoryChips: View {
    let connection: Connection
    let list: ShelfList

    var body: some View {
        let names = connection.facets.value?.categories.map(\.name).filter { !$0.isEmpty } ?? []
        Chips(choices: [("全部", "")] + names.map { ($0, $0) }, chosen: [list.filter.category]) { name in
            var filter = list.filter
            filter.category = name
            Task { await list.choose(filter) }
        }
    }
}
