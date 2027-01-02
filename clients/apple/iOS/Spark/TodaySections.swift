import SparkCore
import SparkMobile
import SwiftUI

/// A copy installed with a free Apple account stops opening after seven days.
struct ExpiryNote: View {
    var body: some View {
        if Installation.endsSoon(Installation.expiry), let expiry = Installation.expiry {
            Note(text: "这个版本\(expiry.momentWords)后打不开。请接上 Mac 重新安装，不要先删除 App。").plainRow()
        }
    }
}

/// The brief and the place where reading stopped. Either one is left out when there is nothing to show.
struct TodaySections: View {
    let connection: Connection
    let marks: Bool
    let selection: ShelfItem.Key?
    /// The two may stand in different columns.
    var showsBrief = true, showsResumed = true

    var body: some View {
        if !showsBrief {
        } else if let problem = connection.brief.problem {
            Note(text: "今日简报没有读到。\(problem)", action: ("重试", { Task { await connection.brief.load() } })).plainRow()
        } else if let brief = connection.brief.value, !brief.items.isEmpty || brief.edition != nil {
            TitledSection {
                let items = [brief.edition].compactMap { $0 } + brief.items
                ForEach(items, id: \.key) { item in
                    ItemRow(item: connection.merged(item), style: .today, selected: chosen(item.key)).itemRow(item.key, selected: chosen(item.key), isLast: item.key == items.last?.key)
                        .modifier(ItemActions(connection: connection, item: connection.merged(item)))
                }
            } header: {
                SectionTitle("今日简报", detail: brief.items.isEmpty ? "" : "未读\(brief.unread)篇，选出\(brief.items.count)篇")
            }
        }
        if !showsResumed {
        } else if let resumed = connection.resumed {
            row(resumed.item.key, resumed.item.title, "这台设备上次读到这里，" + resumed.moved.formatted(.relative(presentation: .named)))
        } else if let activity = connection.stoppedElsewhere, let kind = ResourceKind(rawValue: activity.target.kind),
           let id = activity.target.id {
            row(ShelfItem.Key(kind: kind, id: id), activity.title, stopped(activity))
        }
    }

    private func row(_ key: ShelfItem.Key, _ title: String, _ detail: String) -> some View {
        TitledSection {
            PlainRow(title, detail, isBold: chosen(key))
                .accessibilityAddTraits(.isButton).itemRow(key, selected: chosen(key), isLast: true)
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
                Text("这台设备上有\(connection.store.noted)篇的划线和笔记。同步后会存到 \(connection.service.title)，用同一个账号的手机和平板都能接着读。电脑上能看到读后感和星标，暂时还不显示划线。其他成员看不到。")
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 24) {
                    Button("开始同步") { connection.sync.turn(true) }.fontWeight(.medium)
                    Button("只留在这台设备") { connection.sync.turn(false) }
                }
                .buttonStyle(RoomyButton())
            }
            .font(.callout).foregroundStyle(Color.tone(.ink))
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.vertical, 12)
            .background(Color.tone(.soft), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .plainRow()
        }
    }
}

/// The two headings in the continuous list on 「今天」.
struct TodaySectionHeading: View {
    let title: String
    let count: Int?
    let action: String
    let run: () -> Void
    @ScaledMetric(relativeTo: .headline) private var titleSize = 18.0
    @Environment(\.dynamicTypeSize) private var textSize

    init(_ title: String, count: Int? = nil, action: String, run: @escaping () -> Void) {
        self.title = title
        self.count = count
        self.action = action
        self.run = run
    }

    var body: some View {
        let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            : AnyLayout(HStackLayout(spacing: 7))
        layout {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(title).font(.system(size: titleSize, weight: .semibold))
                    .foregroundStyle(Color.tone(.ink))
                    .accessibilityAddTraits(.isHeader)
                if let count {
                    Text(count, format: .number).font(.subheadline).monospacedDigit()
                        .foregroundStyle(Color.tone(.muted)).accessibilityLabel("\(count)项")
                }
            }
            if !textSize.isAccessibilitySize { Spacer(minLength: 0) }
            Button(action: run) {
                Text(action).font(.subheadline).foregroundStyle(Color.tone(.accent))
                    .frame(minWidth: 44, minHeight: 44).contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .padding(.top, 14)
        .selectionDisabled()
        .listRowInsets(EdgeInsets(top: 0, leading: 21, bottom: 0, trailing: 21))
        .listRowSeparator(.hidden)
        .listRowBackground(PageRowGround())
    }
}

struct SectionTitle: View {
    let title: String
    let detail: String
    let action: (title: String, run: () -> Void)?
    @Environment(\.dynamicTypeSize) private var textSize

    /// The first title under a blue top stands a little further from it than the others from their rows.
    @Environment(\.isAside) private var isAside
    var isFirst = false
    var margin: CGFloat = 21

    init(_ title: String, detail: String = "", isFirst: Bool = false, margin: CGFloat = 21, action: (title: String, run: () -> Void)? = nil) {
        (self.title, self.detail, self.isFirst, self.margin, self.action) = (title, detail, isFirst, margin, action)
    }

    var body: some View {
        if let action {
            // The words at the end are a button of their own.
            HStack(alignment: .firstTextBaseline) {
                title(Text(title)).accessibilityAddTraits(.isHeader)
                Spacer()
                Button(action.title, action: action.run).font(.subheadline.weight(.semibold)).foregroundStyle(Color.tone(.accent)).buttonStyle(.plain)
                    .frame(minWidth: 44, alignment: .trailing).padding(.vertical, 13).contentShape(.rect).padding(.vertical, -13)
            }
            .textCase(nil).listRowInsets(insets)
        } else { plain }
    }

    private var insets: EdgeInsets { EdgeInsets(top: isFirst ? 30 : 24, leading: margin, bottom: 0, trailing: margin) }
    private func title(_ text: Text) -> some View { text.lettered(.section).foregroundStyle(Color.tone(isAside ? .muted : .ink)) }

    @ViewBuilder private var plain: some View {
        let name = Text(title).lettered(.section).foregroundStyle(Color.tone(isAside ? .muted : .ink))
        let more = Text(detail).lettered(.meta).foregroundStyle(Color.tone(.muted)).tightDigits()
        Group {
            if textSize.isAccessibilitySize, !detail.isEmpty {
                VStack(alignment: .leading) { name; more }
            } else {
                HStack(alignment: .firstTextBaseline) { name; Spacer(); more }
            }
        }
        .textCase(nil)
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
        .listRowInsets(insets)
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
        .listRowInsets(EdgeInsets(top: 10, leading: 21, bottom: 0, trailing: 21))
    }
}

/// Choices in one line that scrolls when the text is large.
struct Chips<Value: Hashable>: View {
    let choices: [(title: String, value: Value)]
    let chosen: Set<Value>
    let choose: (Value) -> Void

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(choices, id: \.value) { choice in
                    let on = chosen.contains(choice.value)
                    Button { choose(choice.value) } label: {
                        // Inside the button, so that a finger may land beside the word.
                        Text(choice.title)
                            .font(.footnote.weight(on ? .semibold : .regular))
                            .foregroundStyle(Color.tone(on ? .accent : .ink))
                            .padding(.horizontal, 12).padding(.vertical, 6).frame(minWidth: 44, minHeight: 32)
                            .background(on ? Color.chosen : .clear, in: Capsule())
                            .overlay { if !on { Capsule().strokeBorder(Color.tone(.rule), lineWidth: 1) } }
                            .frame(minHeight: 44).contentShape(.rect)
                    }
                    // A row with several buttons would otherwise answer to every tap at once.
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
        .scrollIndicators(.hidden)
    }
}
