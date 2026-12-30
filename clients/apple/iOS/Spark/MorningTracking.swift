import SparkCore
import SparkMobile
import SwiftUI

struct MorningTracking: View {
    let connection: Connection
    let route: MorningRoute
    @Bindable var desk: MorningDesk
    let report: ResearchArchive?
    @Environment(MobileSession.self) private var session
    @Environment(Place.self) private var place
    @Environment(SparkChrome.self) private var chrome
    @State private var subject = ""
    @State private var feedsOpen = false
    #if targetEnvironment(simulator)
    @State private var preview = false
    #endif

    var body: some View {
        Group {
            switch route {
            case .checks: checks
            case .following: following
            default: settings
            }
        }
        .disabled(desk.store?.loaded != true && route != .checks)
        .sheet(isPresented: $feedsOpen) { StatusSheet(page: .feeds) }
        .onChange(of: session.connection?.id, initial: true) {
            subject = ""
            desk.store = MorningStore.open(in: session, for: connection)
            MorningReminders.shared.refresh(session)
            #if targetEnvironment(simulator)
            preview = false
            #endif
        }
        if let problem = desk.store?.problem {
            FormWords(problem)
            Button("重新读取跟踪设置") {
                desk.store?.reload()
                MorningReminders.shared.refresh(session)
            }.buttonStyle(RoomyButton())
        }
    }

    @ViewBuilder private var checks: some View {
        let rows = desk.checks(session.subscriptions)
        let complete = rows.filter(\.complete).count
        let failed = Set(rows.filter(\.failed).map(\.id))
        let latest = rows.compactMap(\.checked).max()
        StudyLabel(text: latest.map { "上次成功检查 · " + $0.dayWords + " " + $0.clockWords } ?? "来源检查")
        StudyTitle(text: rows.isEmpty ? "尚未添加订阅来源" :
            complete == rows.count ? "\(complete) 个来源已检查" : "今天已检查 \(complete) / \(rows.count) 个来源")
        Text("同一观测的转载合并计数。个人偏好不会隐藏研究中的重要反证。")
            .font(.callout).foregroundStyle(Color.tone(.muted)).lineSpacing(8)
        if !desk.blocked.isEmpty {
            FormWords("有引用资料的内容或访问权限发生变化，请重新查证。")
        }
        VStack(spacing: 0) {
            ForEach(rows) { row in
                Button { feedsOpen = true } label: {
                    HStack {
                        Text(verbatim: row.title).multilineTextAlignment(.leading)
                        Spacer()
                        let time = row.checked.map { (Calendar.current.isDateInToday($0) ? "今天" : $0.dayWords) + " " + $0.clockWords }
                        Text(verbatim: (row.failed ? "未完成 · " : "") + (time ?? "暂无成功记录"))
                            .font(.footnote).foregroundStyle(Color.tone(row.failed ? .warm : .muted))
                        Chevron()
                    }.frame(minHeight: 51).contentShape(.rect)
                }.buttonStyle(.plain)
                Rule()
            }
        }
        if !failed.isEmpty, let feeds = session.subscriptions {
            Button("补查失败的来源") { Task { await feeds.check(failed) } }
                .buttonStyle(StudyAction()).disabled(feeds.progress != nil)
        }
        Button("管理订阅来源") { feedsOpen = true }.buttonStyle(RoomyButton())
        if let report {
            StudyHeading(text: "跟踪范围")
            StudyLine(label: status(report), tone: .signal, title: report.studyTitle, detail: desk.plan) {
                desk.open(.following, for: report)
            }
        }
        Button("调整检查时间") { desk.open(.settings, for: report) }.buttonStyle(RoomyButton())
    }

    private func status(_ report: ResearchArchive) -> String {
        desk.preferences.paused.contains(report.id) ? "已暂停" : "本机关注"
    }

    @ViewBuilder private var following: some View {
        if let report {
            group("研究主题") {
                HStack {
                    Text(verbatim: report.studyTitle).lineLimit(3)
                    Spacer()
                    Button(desk.preferences.paused.contains(report.id) ? "恢复跟踪" : "暂停跟踪") {
                        if desk.preferences.paused.contains(report.id) { desk.preferences.paused.remove(report.id) }
                        else { desk.preferences.paused.insert(report.id) }
                    }.buttonStyle(RoomyButton()).fixedSize()
                }
            }
        }
        if let report, let question = report.openQuestion, desk.follows(report) {
            group("跟踪的问题") {
                StudyLine(label: "跟踪中", title: question, detail: desk.deadline(report).map { $0.dayWords + "复核" } ?? "") {
                    desk.open(.question, for: report)
                }
            }
        }
        group("关注对象") {
            ForEach(desk.preferences.subjects, id: \.self) { name in
                Toggle(name, isOn: Binding(get: { !desk.preferences.disabled.contains(name) }, set: { on in
                    if on { desk.preferences.disabled.remove(name) } else { desk.preferences.disabled.insert(name) }
                })).frame(minHeight: 46)
                Rule()
            }
            HStack {
                TextField("输入关注对象", text: $subject).onSubmit(addSubject)
                Button("添加", action: addSubject).buttonStyle(RoomyButton()).disabled(clean.isEmpty || desk.preferences.subjects.contains(clean))
            }
        }
        Rule()
        Button { desk.open(.settings, for: report) } label: {
            HStack {
                Text("跟踪设置").foregroundStyle(Color.tone(.accent))
                Spacer()
                Text(verbatim: desk.plan).foregroundStyle(Color.tone(.muted))
                Chevron()
            }.frame(minHeight: 44).contentShape(.rect)
        }.buttonStyle(.plain)
        FormWords("关注对象用于当前资料库和身份的普通推荐排序。暂停跟踪不影响重要反证和日期复核。")
        Button("最近关注、研究主题与来源管理") { chrome.sheet = .following }.buttonStyle(RoomyButton())
    }

    private var clean: String { subject.trimmingCharacters(in: .whitespacesAndNewlines) }
    private func addSubject() {
        guard !clean.isEmpty, !desk.preferences.subjects.contains(clean) else { return }
        desk.preferences.subjects.append(clean)
        if desk.preferences.subjects.contains(clean) { subject = "" }
    }

    @ViewBuilder private var settings: some View {
        group("检查频率") {
            Picker("检查频率", selection: $desk.preferences.frequency) {
                ForEach(["手动", "每日", "每周"], id: \.self) { Text($0) }
            }.pickerStyle(.segmented).frame(minHeight: 52)
            if desk.preferences.frequency != "手动" {
                Rule()
                DatePicker("检查时刻", selection: $desk.preferences.time, displayedComponents: .hourAndMinute)
                    .frame(minHeight: 46)
            }
        }
        FormWords("计划按本机时区保存，每周固定在周一。提醒不会启动后台检查。")
        group("本机推荐范围") {
            Picker("本机推荐范围", selection: $desk.preferences.starred) {
                Text("全部资料").tag(false)
                Text("仅星标资料").tag(true)
            }.pickerStyle(.segmented).frame(minHeight: 52)
            Rule()
            HStack { Text("检查设备"); Spacer(); Text("本机").foregroundStyle(Color.tone(.muted)) }.frame(minHeight: 46)
        }
        group("推荐") {
            Toggle("普通推荐个性化", isOn: $desk.preferences.personal).frame(minHeight: 46)
        }
        FormWords("此设置不影响重要反证。")
        group("提醒") {
            #if targetEnvironment(simulator)
            Toggle("提醒预演", isOn: $preview).frame(minHeight: 46)
            if preview {
                quietHours
                FormWords(desk.reminderDescription + "预演不会发送通知。")
            }
            #else
            let reminders = MorningReminders.shared
            Toggle("系统提醒", isOn: Binding(
                get: { desk.preferences.reminder },
                set: { enabled in
                    if let store = desk.store { reminders.setEnabled(enabled, for: store) }
                }
            )).frame(minHeight: 46).disabled(reminders.requesting)
            if desk.preferences.reminder {
                quietHours
                FormWords(desk.reminderDescription)
            }
            if let message = reminders.message { FormWords(message) }
            #endif
        }
        if let subscriptions = session.subscriptions {
            group("订阅来源") {
                Toggle("打开 Spark 时自动检查", isOn: Binding(
                    get: { subscriptions.isAutomatic }, set: { subscriptions.isAutomatic = $0 }
                )).frame(minHeight: 46)
                Button("订阅管理") { feedsOpen = true }.buttonStyle(RoomyButton())
            }
        }
    }

    @ViewBuilder private var quietHours: some View {
        DatePicker("免打扰开始", selection: $desk.preferences.startQuiet, displayedComponents: .hourAndMinute)
        DatePicker("免打扰结束", selection: $desk.preferences.endQuiet, displayedComponents: .hourAndMinute)
    }

    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.footnote.weight(.medium)).foregroundStyle(Color.tone(.muted)).padding(.leading, 12)
            VStack(alignment: .leading, spacing: 0) { content() }
                .padding(.horizontal, 12).background(Color.tone(.sheet), in: RoundedRectangle(cornerRadius: 13))
        }.font(.subheadline).tint(Color.sparkGreen)
    }
}
