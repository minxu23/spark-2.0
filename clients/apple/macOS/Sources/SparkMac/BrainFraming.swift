import Foundation
import SparkCore
import SwiftUI

/// Both optional steps run in one sheet. Looking up a passage leaves the draft
/// and the active question untouched and never changes approved materials.
struct BrainFraming:View {
    let workspace:Workspace
    let jobs:LibraryJobs
    let library:LibraryLocation
    @Binding var frame:ResearchDialogue
    let finish:()->Void
    @State private var words = ""
    @State private var results = [ResearchIndex.Hit]()
    @State private var search:Task<Void,Never>?
    @State private var status = ""
    @Environment(\.dismiss) private var dismiss

    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            Text(frame.step.rawValue).font(.title2.bold())
            Text(frame.question).foregroundStyle(.secondary).lineLimit(3)
            Text(frame.prompt).font(.headline)
            TextField("补充背景、质疑假设，或指出另一种解释",text:$frame.draft,axis:.vertical)
                .lineLimit(3...8).textFieldStyle(.roundedBorder)
            HStack {
                TextField("在本机已载入资料里查证",text:$words).textFieldStyle(.roundedBorder)
                Button("查证") { lookup() }.disabled(words.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
            }
            Text(status).font(.caption).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment:.leading,spacing:12) {
                    ForEach(results,id:\.article.id) { hit in
                        if workspace.local?.location == library,
                           jobs.organization.entries[hit.article.id]?.folded != true,
                           let article = LocalLibrary.researchNote(hit.article.id,at:library),
                           article.sections == hit.article.sections, article.title == hit.article.title,
                           ReviewPermission.forArticle(article,localLibrary:true) == .modelAllowed,
                           TopicSearch.eligible(article), ResearchInspection.access(article) == .normal {
                            Text(article.title).font(.headline)
                            Text(verbatim:hit.passage.text).textSelection(.enabled)
                        }
                    }
                }.frame(maxWidth:.infinity,alignment:.leading)
            }.frame(height:150)
            HStack {
                Button("返回范围") { dismiss() }
                Spacer()
                Button("跳过") { next(true) }
                Button("继续") { next(false) }.buttonStyle(.borderedProminent)
                    .disabled(frame.draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
            }
        }.padding(24).frame(width:540)
        .onDisappear { search?.cancel() }
    }
    private func next(_ skip:Bool) {
        frame.advance(skip:skip)
        if frame.step == .writing { finish() }
    }
    private func lookup() {
        search?.cancel()
        let query = words
        let list = workspace.articles.filter {
            jobs.organization.entries[$0.id]?.folded != true &&
            ReviewPermission.forArticle($0,localLibrary:true) == .modelAllowed &&
            ResearchInspection.access($0) == .normal && TopicSearch.eligible($0)
        }
        results = []; status = "正在查证…"
        search = Task {
            do {
                let index = try await ResearchIndex.build(list)
                let hits = try await index.search(query,limit:4)
                try Task.checkCancellation()
                results = hits
                status = hits.isEmpty ? "未命中，请调整检索词。" : "仅供本轮核对，原段不会自动加入选材。"
            } catch { if !Task.isCancelled { status = "请检查资料库权限后重试。" } }
        }
    }
}
