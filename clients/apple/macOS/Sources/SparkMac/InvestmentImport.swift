import SparkCore
import SwiftUI

extension InvestmentStore {
    /// Adds the common metrics the project does not have yet.
    func start(_ id: String, _ chosen: Set<String>, for subject: String = "") async throws {
        guard let project = entry(id)?.project else { return }
        let (existing, currency) = project.starting(for: subject)
        let changes = InvestmentStarters.metrics.filter { chosen.contains($0.name) && !existing.contains($0.name) }
            .map { InvestmentChange("metric", Self.newID("m"), $0.data(currency: currency).setting("subject", subject.isEmpty ? nil : .text(subject))) }
        if !changes.isEmpty { try await write(id, changes) }
    }

    /// The project that already studies this company, by code and market or else by name.
    func duplicate(_ company: InvestmentStarters.Company, in place: String) -> Entry? {
        active.first { entry in
            guard (entry.remote?.link.id ?? "") == place else { return false }
            return (entry.project.info.data["subjects"]?.array ?? []).contains {
                company.code.isEmpty || $0.text("code").isEmpty ? $0.text("name") == company.name
                    : $0.text("code").uppercased() == company.code.uppercased() && ($0.text("market").isEmpty || company.market.isEmpty || InvestmentStarters.region($0.text("market")) == InvestmentStarters.region(company.market))
            }
        }
    }
}

extension InvestmentProject {
    /// Names of the metrics this subject has, or the project as a whole, and the currency new ones are counted in.
    func starting(for subject: String) -> (existing: Set<String>, currency: String) {
        let data = subject.isEmpty ? info.data["subjects"]?.array.first : subjects.first { $0.id == subject }?.data
        return (Set(current("metric").filter { $0.text("subject") == subject }.map { $0.text("name") }), data?.text("currency") ?? "")
    }
}

struct InvestmentStarterSheet: View {
    let store: InvestmentStore
    let project: String
    @State private var chosen = Set<String>()
    @State private var subject = ""
    @State private var started = false
    @State private var error = ""
    @State private var saving = false
    @Environment(\.dismiss) private var dismiss
    @Environment(ReaderPreferences.self) private var prefs

    var body: some View {
        if let entry = store.entry(project) {
            let subjects = entry.outlook ? entry.project.subjects : [], (existing, currency) = entry.project.starting(for: subject)
            InvestmentFrame("加入常用指标", error: error) {
                Text("只建立指标，不填数值。单位和口径之后可以修改。").foregroundStyle(Theme.muted)
                if !subjects.isEmpty {
                    InvestmentLabelled("对象") {
                        Picker("对象", selection: Binding(get: { subject }, set: { choose($0, entry.project) })) {
                            Text("不指定").tag("")
                            ForEach(subjects) { Text($0.name).tag($0.id) }
                        }.secondaryPicker().labelsHidden()
                    }
                }
                ForEach(InvestmentStarters.metrics, id: \.name) { item in
                    let added = existing.contains(item.name), data = item.data(currency: currency)
                    Toggle(isOn: Binding(get: { added || chosen.contains(item.name) }, set: { if $0 { chosen.insert(item.name) } else { chosen.remove(item.name) } })) {
                        Text(item.name + "　") + Text(added ? "已在项目里" : data.text("unit") + " · " + InvestmentLabel.value("span", item.span)).foregroundStyle(Theme.muted)
                    }.toggleStyle(.checkbox).disabled(added)
                }
            } actions: {
                Button("加入") {
                    saving = true
                    Task {
                        defer { saving = false }
                        do { try await store.start(project, chosen, for: subject); dismiss() } catch { self.error = InvestmentMessage.text(error, entry.project) }
                    }
                }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).tint(prefs.control).disabled(saving || chosen.isEmpty)
            }
            .onAppear {
                guard !started else { return }
                started = true
                let all = Set(InvestmentStarters.metrics.map(\.name))
                choose(subjects.first { !all.isSubset(of: entry.project.starting(for: $0.id).existing) }?.id ?? "", entry.project)
            }
        }
    }

    private func choose(_ id: String, _ project: InvestmentProject) {
        subject = id
        chosen = Set(InvestmentStarters.metrics.map(\.name)).subtracting(project.starting(for: id).existing)
    }
}

/// Makes one project for each company of a pasted list, after showing what will be made.
struct InvestmentListSheet: View {
    let store: InvestmentStore
    let done: (String) -> Void
    @State private var text = ""
    @State private var place = ""
    @State private var metrics = true
    @State private var questions = true
    /// Companies to make although a project for them exists.
    @State private var forced = Set<String>()
    @State private var made: [String: String] = [:]
    @State private var requests: [String: String] = [:]
    @State private var progress = ""
    @State private var error = ""
    @State private var work: Task<Void, Never>?
    @Environment(\.dismiss) private var dismiss
    @Environment(ReaderPreferences.self) private var prefs

    private func key(_ item: InvestmentStarters.Company) -> String { [item.name, item.code, item.market, item.currency].joined(separator: "|") }

    private func wanted(_ item: InvestmentStarters.Company) -> Bool {
        made[key(item)] == nil && (store.duplicate(item, in: place) == nil || forced.contains(key(item)))
    }

    var body: some View {
        let list = InvestmentStarters.companies(in: text), companies = list.found, open = companies.filter(wanted)
        InvestmentFrame("批量新建研究项目", width: 640, error: error) {
            Text("每行一家公司：名称，代码，市场，币种。后三项可以不填。也可以从表格里复制后粘贴。").foregroundStyle(Theme.muted)
            TextEditor(text: $text).font(.system(size: 13, design: .monospaced)).scrollContentBackground(.hidden).frame(minHeight: 110, maxHeight: 180).padding(4)
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.field)).accessibilityLabel("公司名单").disabled(work != nil)
            Text("例如：示例科技").font(.caption).foregroundStyle(Theme.muted)
            if store.places.count > 1 {
                InvestmentLabelled("保存在") {
                    Picker("保存在", selection: $place) { ForEach(store.places) { Text($0.name).tag($0.id) } }.secondaryPicker().labelsHidden().fixedSize().disabled(work != nil)
                }
            }
            Toggle("加入常用指标（\(InvestmentStarters.metrics.count) 个，不含数值）", isOn: $metrics)
            Toggle("加入公司研究的核心问题", isOn: $questions)
            ForEach(list.problems, id: \.self) { Text($0).foregroundStyle(Theme.gold) }
            ForEach(companies, id: \.line) { item in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(item.name).fontWeight(.medium)
                    Text([item.code, item.market, item.currency].filter { !$0.isEmpty }.joined(separator: " · ")).foregroundStyle(Theme.muted)
                    Spacer()
                    if made[key(item)] != nil { Text("已建立").foregroundStyle(Theme.muted) }
                    else if let known = store.duplicate(item, in: place) {
                        Text("已有项目「\(known.project.info.name)」").foregroundStyle(Theme.gold).lineLimit(1)
                        Toggle("仍然新建", isOn: Binding(get: { forced.contains(key(item)) }, set: { if $0 { forced.insert(key(item)) } else { forced.remove(key(item)) } })).toggleStyle(.checkbox)
                    }
                }.padding(.vertical, 3)
            }
            if !progress.isEmpty { ProgressView(progress).controlSize(.small) }
        } actions: {
            Button("建立 \(open.count) 个项目") { make(open) }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).tint(prefs.control)
                .disabled(work != nil || open.isEmpty)
        }
        .onAppear { if !store.places.contains(where: { $0.id == place }) { place = store.places.first?.id ?? "" } }
        .onDisappear { work?.cancel() }
        .interactiveDismissDisabled(work != nil)
    }

    private func make(_ companies: [InvestmentStarters.Company]) {
        let zone = TimeZone.current.identifier, topic = InvestmentQuestions.topic("公司研究")
        error = ""
        work = Task {
            defer { work = nil; progress = "" }
            var last = "", incomplete: [String] = []
            for (index, item) in companies.enumerated() {
                guard !Task.isCancelled else { return }
                progress = "正在建立 \(index + 1) / \(companies.count)：" + item.name
                // Trying again after a lost answer must not make the project twice.
                let request = requests[key(item)] ?? UUID().uuidString
                requests[key(item)] = request
                do {
                    last = try await store.create(kind: "security", data: ["name": .text(item.name), "topic": "公司研究", "timezone": .text(zone.contains("/") ? zone : "UTC"),
                                                                           "subjects": [item.subject]], in: place, request: request)
                    made[key(item)] = last
                } catch {
                    self.error = "已建立 \(index) 个，「\(item.name)」没有建立：" + InvestmentMessage.text(error, nil) + "可以再试一次，已建立的不会重复。"
                    return
                }
                do {
                    if metrics { try await store.start(last, Set(InvestmentStarters.metrics.map(\.name))) }
                    if questions { try await store.ask(last, topic, InvestmentQuestionList.core(topic)) }
                } catch { incomplete.append(item.name) }
            }
            if !incomplete.isEmpty { store.notice = .init(project: last, text: "项目已建好，但这些项目的指标或问题没有加全：" + incomplete.joined(separator: "、") + "。可以在项目里补上。") }
            done(last)
            dismiss()
        }
    }
}
