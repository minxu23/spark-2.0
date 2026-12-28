import SwiftUI

extension Organization {
    struct AliasEdit: Codable {
        let name: String
        let before: String?
        let after: String?
    }

    /// Build a complete proposal in memory. No change is visible until all inputs have passed.
    mutating func combine(_ names: [String], into target: String,
                          validate: (String) throws -> Void = { _ in }) throws {
        let original = merged ?? [:]
        var aliases = original
        func canonical(_ key: String) throws -> String {
            var cursor = key, visited = Set<String>()
            while let next = aliases[cursor] {
                guard visited.insert(cursor).inserted else { throw LibraryWriter.Failure("已有主题合并关系形成循环。") }
                cursor = next
            }
            return cursor
        }
        let destination = try canonical(target)
        guard !destination.isEmpty, !names.isEmpty else { throw LibraryWriter.Failure("请选择要合并的主题。") }
        for source in names {
            guard !source.isEmpty, source != destination else { throw LibraryWriter.Failure("目标不能同时作为来源。") }
            try validate(source)
            aliases[source] = destination
        }
        let affected = Set(names)
        for key in original.keys {
            var cursor = key, seen = Set<String>()
            while seen.insert(cursor).inserted {
                if affected.contains(cursor) { aliases[key] = destination; break }
                guard let next = original[cursor] else { break }
                cursor = next
            }
        }
        let edits = aliases.keys.sorted().compactMap { key in
            original[key] == aliases[key] ? nil : AliasEdit(name: key, before: original[key], after: aliases[key])
        }
        guard !edits.isEmpty else { return }
        let change = Change(action: "合并主题 · " + destination, before: [:], previousStars: [:], aliasEdits: edits)
        merged = aliases
        history = Array(([change] + history).prefix(30))
    }

    mutating func restoreAliases(_ edits: [AliasEdit]) -> Bool {
        var all = merged ?? [:]
        guard edits.allSatisfy({ all[$0.name] == $0.after }) else { return false }
        for edit in edits { all[edit.name] = edit.before }
        merged = all.isEmpty ? nil : all
        return true
    }
}

struct TopicMerge: View {
    let jobs: LibraryJobs
    let names: [String]
    @State private var presenting = false
    @State private var selected = Set<String>()
    @State private var target = ""
    @State private var error = ""
    @State private var original = [String: String]()

    var body: some View {
        Button("合并主题…") {
            original = jobs.latestOrganization().merged ?? [:]
            selected = []
            target = names.first ?? ""
            error = ""
            presenting = true
        }
        .disabled(names.count < 2)
        .sheet(isPresented: $presenting) {
            VStack(alignment: .leading, spacing: 14) {
                Text("合并主题").font(.title2)
                Picker("保留主题", selection: $target) {
                    ForEach(names, id: \.self) { Text($0).tag($0) }
                }.onChange(of: target) { selected.remove(target) }
                List(names.filter { $0 != target }, id: \.self) { name in
                    Toggle(name, isOn: Binding(get: { selected.contains(name) }, set: { on in
                        if on { selected.insert(name) } else { selected.remove(name) }
                    }))
                }
                Text(error.isEmpty ? "只调整本机主题归属，保留原文。可在「整理资料」撤销。" : error)
                    .font(.callout).foregroundStyle(Theme.muted)
                HStack {
                    Spacer()
                    Button("取消") { presenting = false }.keyboardShortcut(.cancelAction)
                    Button("将所选的 \(selected.count) 个主题归入「\(target)」") {
                        var state = jobs.latestOrganization()
                        guard (state.merged ?? [:]) == original else {
                            error = "主题已在其他窗口变更。请关闭并重新选择。"
                            return
                        }
                        do {
                            try state.combine(selected.sorted(), into: target)
                            jobs.organization = state
                            presenting = false
                        } catch { self.error = error.localizedDescription }
                    }.disabled(selected.isEmpty || target.isEmpty)
                }
            }.padding(22).frame(width: 480, height: 470)
        }
    }
}
