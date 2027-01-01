import Foundation
import SparkCore
import SwiftUI

/// An explicit watch is independent of a research report. Only the watch and
/// opaque receipts persist. Candidate text is rebuilt on demand.
struct BrainWatchList: View {
    let workspace: Workspace
    let jobs: LibraryJobs
    let location: LibraryLocation
    let ids:[String]
    let scope:SparkBrain.Scope

    @State private var preferences:SparkBrain.Tracking?
    @State private var word = ""
    @State private var date = Date.now.addingTimeInterval(86400)
    @State private var setDate = false
    @State private var error = ""
    @State private var cards = [SparkBrain.Signal]()
    @State private var due = [String]()
    @State private var coverage = ""
    private var key:String { "Spark.Brain.Watches."+scope.space }
    private var hidden:Set<String> {
        Set(jobs.organization.entries.compactMap { $0.value.folded ? $0.key : nil })
    }

    var body:some View {
        DisclosureGroup("关注与到期核对") {
            VStack(alignment:.leading,spacing:8) {
                TextField("跟踪一个名称或短语",text:$word).textFieldStyle(.roundedBorder)
                Toggle("设定复核时间",isOn:$setDate)
                if setDate { DatePicker("复核",selection:$date) }
                Button("加入跟踪") {
                    let name = word.trimmingCharacters(in:.whitespacesAndNewlines)
                    update { state in
                        state.follows.insert(name)
                        if setDate { state.deadlines[name] = date }
                    }
                    word = ""
                }.disabled(word.trimmingCharacters(in:.whitespacesAndNewlines).count < 2)
                if let state = preferences {
                    ForEach(state.follows.sorted(),id:\.self) { topic in
                        HStack {
                            Text(topic)
                            if let deadline = state.deadlines[topic] {
                                Text(deadline.formatted()).font(.caption)
                            }
                            Spacer()
                            Menu("管理") {
                                Button(state.paused.contains(topic) ? "恢复" : "暂停") {
                                    update { state in
                                        if !state.paused.insert(topic).inserted { state.paused.remove(topic) }
                                    }
                                }
                                Button("采用上方复核时间") { update { $0.deadlines[topic] = date } }
                                Button("结束跟踪") {
                                    update { state in
                                        state.deadlines[topic] = nil
                                        state.follows.remove(topic)
                                        state.paused.remove(topic)
                                    }
                                }
                            }.fixedSize()
                        }
                    }
                }
                Button("检查最近收录") { scan() }.disabled(preferences?.follows.isEmpty != false)
                Text(coverage).font(.caption).foregroundStyle(.secondary)
                ForEach(due,id:\.self) { topic in
                    HStack {
                        Text(topic+" · 已到复核时间，结果待确认")
                        Button("已核对") { update { $0.deadlines[topic] = nil } }
                    }
                }
                ForEach(cards) { card in
                    if let article = current(card) {
                        HStack {
                            Button { if let fresh = current(card) { workspace.open(fresh) } }
                            label: { Text(article.title) }.buttonStyle(.link)
                            Button("已阅") { update { $0.mark(card) } }
                            Button("稍后") { update { $0.postpone(card,until:.now.addingTimeInterval(3600)) } }
                        }
                        Text(card.topic+" · "+card.change+" · "+card.uncertainty).font(.caption).foregroundStyle(.secondary)
                    }
                }
                if !error.isEmpty { Text(error).foregroundStyle(.secondary) }
            }.padding(.vertical,8)
        }.onAppear {
            if let data = UserDefaults.standard.data(forKey:key) {
                guard let state = try? JSONDecoder().decode(SparkBrain.Tracking.self,from:data), state.scope == scope else {
                    error = "跟踪设置不可用，请检查资料库身份后重新打开。"; return
                }
                preferences = state
            } else { preferences = .init(scope:scope) }
            recomputeDue()
        }
        .onChange(of:Calendar.current.dateComponents([.day,.hour,.minute],from:.now)) { recomputeDue() }
        .onChange(of:hidden) { cards = []; coverage = "" }
        .onChange(of:workspace.local?.generation) { cards = []; coverage = "" }
        .onChange(of:ids) { cards = []; coverage = "" }
    }

    private func recomputeDue() {
        guard let state = preferences else { return }
        due = state.deadlines.filter { $0.value <= .now && !state.paused.contains($0.key) }.keys.sorted()
    }

    private func update(_ change:(inout SparkBrain.Tracking)->Void) {
        // 「今天」 may have written since this page was opened.
        let latest = UserDefaults.standard.data(forKey:key).flatMap { try? JSONDecoder().decode(SparkBrain.Tracking.self,from:$0) }
        guard var state = latest ?? preferences, scope == state.scope else { return }
        change(&state)
        guard let data = try? JSONEncoder().encode(state) else { error = "未能保存，请检查存储后重试。"; return }
        UserDefaults.standard.set(data,forKey:key)
        preferences = state
        cards.removeAll { state.read.contains($0.id) || state.paused.contains($0.topic) ||
            !state.follows.contains($0.topic) || (state.later[$0.id] ?? .distantPast) > .now }
        due = state.deadlines.filter { $0.value <= .now && !state.paused.contains($0.key) }.keys.sorted()
    }

    private func current(_ card:SparkBrain.Signal) -> Article? {
        guard workspace.local?.location == location, card.scope == scope,
              let cached = workspace.articles.first(where:{ ResearchArchive.fingerprint("watch",[$0.id]) == card.source }),
              !hidden.contains(cached.id),let fresh = LocalLibrary.researchNote(cached.id,at:location),
              fresh.title == cached.title, fresh.sections == cached.sections,
              ResearchInspection.access(fresh) == .normal, ReviewPermission.forArticle(fresh,localLibrary:true) == .modelAllowed,
              ReviewScope.Material(fresh,localLibrary:true).evidenceSource.revision == card.revision else { return nil }
        return cached
    }

    private func scan() {
        guard var state = preferences, state.scope == scope, workspace.local?.location == location else { return }
        guard let subjects = try? BrainSubjectSettings(scope:scope).load() else {
            cards = []; coverage = "主题校正记录不可用，请检查本机设置。"; return
        }
        var signals = [SparkBrain.Signal](), expected = Set<String>(), grants = [String:String]()
        let now = Date.now
        let watch = state.follows.subtracting(state.paused).sorted()
        let dates = Dictionary(workspace.articles.map { ($0.id,$0.modified ?? .distantPast) },uniquingKeysWith:max)
        for id in ids {
            let key = ResearchArchive.fingerprint("watch",[id])
            expected.insert(key)
            guard !hidden.contains(id), let item = LocalLibrary.researchNote(id,at:location),
                  ResearchInspection.access(item) == .normal, ReviewPermission.forArticle(item,localLibrary:true) == .modelAllowed
            else { state.check(key,status:.denied,at:now); continue }
            let record = ReviewScope.Material(item,localLibrary:true)
            let source = record.evidenceSource
            state.check(key,status:.complete,at:now,revision:source.revision)
            grants[key] = source.revision
            let names = Set(watch + subjects.aliases.map(\.name))
            let terms = names.filter { name in
                item.title.localizedCaseInsensitiveContains(name) ||
                item.sections.contains { $0.localizedCaseInsensitiveContains(name) }
            }
            let manual = subjects.corrections[key] != nil
            var matched = subjects.topics(for:key,terms:Array(terms),on:now)
            if !manual { matched.formUnion(terms) }
            for topic in watch where matched.contains(topic) {
                signals.append(.init(scope:scope,event:source.carrier ?? source.revision,version:source.revision,
                    source:key,revision:source.revision,topic:topic,intent:.information,
                    observed:dates[id] ?? .distantPast,received:now,basis:item.title,baseline:"手动关注",
                    change:manual ? "按校正主题归入" : "命中关注词",uncertainty:"相关性与证据增量待核",next:"查看原文"))
            }
        }
        let brief = state.preview(signals,expected:expected,grants:grants,at:now,freshness:60)
        cards = brief.cards
        due = brief.due
        coverage = "检查 \(grants.count)/\(expected.count) 篇 · "+now.formatted(date:.omitted,time:.shortened)
        if !brief.incomplete.isEmpty { coverage += " · 部分资料不可用，请刷新后补查。" }
        else if brief.quiet { coverage += " · 范围内未命中关注词。" }
        update { $0 = state }
    }
}
