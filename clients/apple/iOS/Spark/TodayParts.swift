import SparkCore
import SparkMobile
import SwiftUI

/// The line under the title of 「今天」. It is one line, so nothing below it moves. Only the largest text sizes may take two.
struct TodayStatus: View {
    let connection: Connection
    let open: (StatusPage) -> Void
    /// On the blue top every line is white in the light, so a warning has its sign.
    var onBlue = false
    /// Today's brief stands below this line, so there is nothing to say about writing one.
    var hasBrief = false
    @Environment(MobileSession.self) private var session
    @Environment(Place.self) private var place
    @Environment(\.dynamicTypeSize) private var textSize

    private struct Line {
        let text: String
        var tone = Tone.muted
        var symbol: String?
        var hint = ""
        var run: (() -> Void)?
        /// What stands behind a short rule on the blue, after a comma elsewhere.
        var more: String?
    }

    var body: some View {
        if let line {
            Group {
            if let run = line.run {
                Button(action: run) { words(line).padding(.vertical, 12).contentShape(.rect).padding(.vertical, -12) }.buttonStyle(.plain).accessibilityHint(line.hint)
            } else { words(line) }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        }
    }

    private func words(_ line: Line) -> some View {
        // Very large letters leave no room for both on a line, so what stands behind the rule goes below.
        let isStacked = onBlue && line.more != nil && textSize.isAccessibilitySize
        let layout = isStacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(spacing: 6))
        return layout {
            if let symbol = line.symbol ?? (onBlue && line.tone == .warm ? "exclamationmark.triangle" : nil) { Image(systemName: symbol).accessibilityHidden(true) }
            Text(simplified: onBlue ? line.text : [line.text, line.more].compactMap { $0 }.joined(separator: "，")).lineLimit(textSize.isAccessibilitySize ? 2 : 1).monospacedDigit()
            if onBlue, let more = line.more {
                if !isStacked { Rectangle().frame(width: 1, height: 12).opacity(0.4).padding(.horizontal, 4).accessibilityHidden(true) }
                Text(simplified: more).lineLimit(1).monospacedDigit()
            }
        }
        .lettered(.status).foregroundStyle(!onBlue ? Color.tone(line.tone) : line.tone == .muted ? .onBlueFaint : .onBlue)
    }

    /// Without a network nothing else can be done, so that comes first.
    private var line: Line? {
        let guests = connection.guests, name = guests?.name ?? "服务", feeds = session.subscriptions, episodes = session.episodes
        let last = guests?.last ?? feeds?.lastChecked, since = last.map { "，更新于 " + Self.time($0) } ?? ""
        if session.isOffline { return Line(text: "离线" + since, tone: .warm) }
        let there = guests?.problem != nil ? 0 : guests?.service.tasks.value?.count { ["queued", "running"].contains($0.state) } ?? 0
        // The brief is not a programme, and it has words of its own below.
        let programmes = episodes?.open.filter { !$0.isBrief } ?? [], brief = hasBrief ? nil : episodes?.briefStatus
        let here = episodes?.isWorking == true && (brief != .writing || !programmes.isEmpty) ? max(1, programmes.count) : 0
        if here > 0 { return Line(text: "正在整理\(here + there)期节目", tone: .accent, symbol: "sparkles", hint: "打开整理任务") { open(.jobs) } }
        if there > 0 { return Line(text: "正在整理\(there)期节目", tone: .accent, symbol: "cloud", hint: "打开任务中心") { open(.tasks) } }
        let mine = { place.tab = .mine }
        if session.isExpired { return Line(text: "服务的授权已到期", tone: .warm, hint: "打开「我的」", run: mine) }
        if session.connection == nil, session.restoreProblem != nil, !session.restoring { return Line(text: "连不上服务", tone: .warm, hint: "打开「我的」", run: mine) }
        if guests?.problem != nil || guests?.service.unconfirmed == true { return Line(text: "连不上 \(name)" + since, tone: .warm) }
        if let halt = episodes?.halt { return Line(text: halt, tone: .warm, hint: "打开整理任务") { open(.jobs) } }
        if let problem = feeds?.problem { return Line(text: problem, tone: .warm, hint: "打开订阅") { open(.feeds) } }
        if let progress = feeds?.progress { return Line(text: "正在检查订阅，\(progress.done)/\(progress.total)", hint: "打开订阅") { open(.feeds) } }
        if !programmes.isEmpty { return Line(text: "\(programmes.count)篇等待整理", hint: "打开整理任务") { open(.jobs) } }
        switch brief {
        case .writing: return Line(text: "正在写今日简报", tone: .accent, symbol: "sparkles", hint: "打开整理任务") { open(.jobs) }
        case .waiting(let why): return Line(text: "简报稍后再写，\(why)", hint: "打开整理任务") { open(.jobs) }
        case .failed(let why): return Line(text: "简报没写成，\(why)", tone: .warm, hint: "打开整理任务") { open(.jobs) }
        case .needsModel:
            if connection.isLocal, connection.facets.value?.total == 0 { return nil }
            return Line(text: "选一个模型，才能写今日简报", hint: "打开「助手与模型」") { open(.assistant) }
        case nil: break
        }
        // The morning page already has a date heading. Reserve a status
        // row only for active jobs and problems that need attention.
        guard onBlue else { return nil }
        let day = Date().dayWords + "，" + Date().formatted(.dateTime.weekday(.wide).locale(Locale(identifier: "zh-Hans"))), facets = connection.facets.value
        guard let facets, let unread = facets.lists?.unread else { return Line(text: day) }
        return Line(text: day, more: facets.total == 0 ? "暂无资料" : unread == 0 ? "全部已读" : "\(unread.words)篇未读")
    }

    private static func time(_ date: Date) -> String {
        Calendar.current.isDateInToday(date) ? date.clockWords : date.dayWords
    }
}

/// The article that was left in the middle, and how far it was read.
struct ResumedRow: View {
    let title: String
    let part: Double
    let isBold: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text(simplified: title).lettered(.title).fontWeight(isBold ? .bold : .semibold).foregroundStyle(Color.tone(.ink))
            Capsule().fill(Color.tone(.rule)).frame(height: 3)
                .overlay { GeometryReader { Capsule().fill(Color.tone(.signal)).frame(width: $0.size.width * min(1, max(0, part))) } }
        }
        .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
        .accessibilityValue("已读 \(Int((part * 100).rounded()))%")
    }
}

struct Chevron: View {
    var body: some View { Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color.tone(.muted)).accessibilityHidden(true) }
}

/// What ＋ can begin with.
enum Adding: String, Identifiable {
    case feed, link, note, file

    /// While there is nothing yet.
    static let first = [Self.feed, .link, .note]
    var id: Self { self }

    var title: String {
        switch self {
        case .feed: "添加订阅"
        case .link: "粘贴链接"
        case .note: "新建随手记"
        case .file: "选择文件"
        }
    }

    var symbol: String {
        switch self {
        case .feed: "dot.radiowaves.up.forward"
        case .link: "link"
        case .note: "pencil"
        case .file: "doc"
        }
    }
}

struct AddMenu: View {
    @Binding var adding: Adding?
    @Environment(MobileSession.self) private var session

    var body: some View {
        Menu {
            ForEach([Adding.link, .note, .file] + (session.subscriptions == nil ? [] : [.feed])) { start in Button(start.title, systemImage: start.symbol) { adding = start } }
        } label: { Label("收录", systemImage: "plus") }
            .menuStyle(.button).menuOrder(.fixed)
    }
}

extension View {
    func adds(_ adding: Binding<Adding?>, to connection: Connection) -> some View { modifier(Adds(adding: adding, connection: connection)) }

    /// Shows for a moment how the last step can be taken back.
    func undoes(speaks: Bool = true) -> some View { modifier(Undoes(speaks: speaks)) }
}

private struct Adds: ViewModifier {
    @Binding var adding: Adding?
    let connection: Connection
    @Environment(MobileSession.self) private var session

    func body(content: Content) -> some View {
        content.sheet(item: $adding) { start in
            if start == .feed { if let subscriptions = session.subscriptions { AddFeedView(subscriptions: subscriptions) } } else { AddView(connection: connection, start: start) }
        }
    }
}

struct UndoToast: View {
    let text: String
    let undo: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            Text(text)
            Button("撤销", action: undo).fontWeight(.semibold).foregroundStyle(Color.tone(.accent)).frame(minWidth: 44, minHeight: 44).contentShape(.rect)
        }
        .font(.callout).foregroundStyle(Color.tone(.ink))
        .padding(.horizontal, 18)
        .floating()
        .padding(.bottom, 12)
    }
}

private struct Undoes: ViewModifier {
    /// The page below a cover says it already.
    let speaks: Bool
    @Environment(Place.self) private var place
    @Environment(\.tabRoom) private var room
    @Environment(\.accessibilityVoiceOverEnabled) private var spoken

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if let undo = place.undo {
                UndoToast(text: undo.text) {
                    place.undo = nil
                    undo.run()
                }
                .padding(.bottom, place.isFull ? 0 : room)
                .task(id: undo.id) {
                    if spoken, speaks { AccessibilityNotification.Announcement(undo.text + "，可以撤销").post() }
                    guard (try? await Task.sleep(for: .seconds(spoken ? 15 : 5))) != nil else { return }
                    if place.undo?.id == undo.id { place.undo = nil }
                }
            }
        }
    }
}
