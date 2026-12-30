import Foundation
import SwiftUI
import SparkCore

/// A correction belongs to one local library and owner. The original file is untouched.
struct BrainSubjectSettings {
    let scope: SparkBrain.Scope
    let defaults: UserDefaults

    init(scope:SparkBrain.Scope, defaults:UserDefaults = .standard) {
        self.scope = scope
        self.defaults = defaults
    }

    static func personal(_ location:LibraryLocation) -> SparkBrain.Scope {
        .init(space:ResearchArchive.fingerprint("local",[location.folder.path,String(location.inode)]),member:"owner")
    }
    private var key:String {
        "Spark.Brain.Subjects."+ResearchArchive.fingerprint("preferences",[scope.space,scope.member])
    }
    func load() throws -> SparkBrain.Subjects {
        guard let raw = defaults.data(forKey:key) else { return .init() }
        return try JSONDecoder().decode(SparkBrain.Subjects.self,from:raw)
    }

    @MainActor func set(_ topics:Set<String>?, for document:String) throws {
        var settings = try load()
        settings.corrections[document] = topics
        defaults.set(try JSONEncoder().encode(settings),forKey:key)
    }
}

struct BrainSubjectEditor:View {
    let location:LibraryLocation
    let articleID:String
    let authorized:() -> Bool
    @State private var text = ""
    @State private var message = ""
    private var key:String { ResearchArchive.fingerprint("watch",[articleID]) }
    private var settings:BrainSubjectSettings { .init(scope:BrainSubjectSettings.personal(location)) }
    var body:some View {
        DisclosureGroup("校正关注主题") {
            TextField("多个主题用顿号隔开",text:$text)
            HStack {
                Button("保存") {
                    let names = text.components(separatedBy:CharacterSet(charactersIn:"、，,"))
                        .map { $0.trimmingCharacters(in:.whitespacesAndNewlines) }.filter { !$0.isEmpty }
                    guard !names.isEmpty else { message = "请填写主题或选用自动识别。"; return }
                    update(Set(names))
                }
                Button("排除此文") { update([]) }
                Button("自动识别") { update(nil) }
            }
            Text(message).font(.caption).foregroundStyle(.secondary)
        }
        .onAppear {
            guard authorized() else { return }
            do { show(try settings.load().corrections[key]) }
            catch { message = "无法读取本机校正记录。" }
        }
    }
    private func show(_ topics:Set<String>?) {
        text = topics?.sorted().joined(separator:"、") ?? ""
        message = topics == nil ? "按关注词识别" : topics?.isEmpty == true ? "不参与关注词匹配" : "仅匹配这些关注主题"
    }
    private func update(_ topics:Set<String>?) {
        guard authorized() else { message = "资料已变化，请重新打开。"; return }
        do { try settings.set(topics,for:key); show(topics) }
        catch { message = "无法保存，已保留原设置。" }
    }
}
