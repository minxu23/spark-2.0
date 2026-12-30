import SwiftUI
import SparkCore

struct ReaderRelationButton: View {
    let workspace: Workspace
    let library: LocalLibrary
    let articleID: String
    let index: ContentRelationIndex
    @Environment(ReaderPreferences.self) private var prefs
    @State private var relations: ContentRelations?
    @State private var generation: UUID?
    @State private var showing = false
    @State private var reviewed = [BrainRelated.Match]()
    private var hidden:Set<String> { Set(workspace.jobs?.organization.entries.compactMap { $0.value.folded ? $0.key : nil } ?? []) }
    private func preview(_ match:BrainRelated.Match) -> (article:Article,quote:String)? {
        guard workspace.local?.generation == library.generation, workspace.selected?.id == articleID else { return nil }
        return BrainRelated.preview(match,from:articleID,location:library.location,hidden:hidden)
    }

    private func canCorrect() -> Bool {
        guard workspace.local?.generation == library.generation, workspace.selected?.id == articleID,
              !hidden.contains(articleID), let fresh = LocalLibrary.researchNote(articleID,at:library.location),
              fresh.sections == workspace.selected?.sections, ResearchInspection.access(fresh) == .normal,
              ReviewPermission.forArticle(fresh,localLibrary:true) == .modelAllowed else { return false }
        return true
    }

    var body: some View {
        let matches = generation == library.generation
            ? (relations?.related(to: articleID) ?? []).filter { match in
                (prefs.layout.related || match.isExplicit) && ContentRelations.isReadable(match.item) &&
                    ReviewPermission.forArticle(match.item, localLibrary: true) != .readOnly &&
                    workspace.jobs?.organization.entries[match.id]?.folded != true
            } : []
        HStack(spacing: 0) {
            if !matches.isEmpty || prefs.layout.related {
                Button("资料关联", systemImage: "link") { showing.toggle() }
                    .labelStyle(.iconOnly)
                    .foregroundStyle(prefs.accent)
                    .frame(width: 36, height: 36)
                    .help("查看资料关联")
                    .accessibilityIdentifier("reader.contentRelations")
                    .popover(isPresented: $showing) {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 12) {
                                Text("资料关联").font(.headline)
                                if prefs.layout.related {
                                    if canCorrect() {
                                        BrainSubjectEditor(location:library.location,articleID:articleID,authorized:canCorrect)
                                            .id(articleID)
                                    }
                                    if reviewed.isEmpty && matches.isEmpty {
                                        Text("尚无可核实的关联资料").foregroundStyle(.secondary)
                                    }
                                    ForEach(reviewed.prefix(5)) { link in
                                        if let source = preview(link) {
                                            Button {
                                                guard let allowed = preview(link),
                                                      let item = workspace.articles.first(where:{ $0.id == allowed.article.id }),
                                                      item.sections == allowed.article.sections else { return }
                                                showing = false
                                                workspace.open(item,paragraph:link.anchor.paragraph-1)
                                            } label: {
                                                VStack(alignment:.leading,spacing:4) {
                                                    Text(source.article.title).foregroundStyle(prefs.accent)
                                                    Text(link.reason).font(.caption)
                                                    Text(verbatim:source.quote).lineLimit(3).foregroundStyle(Theme.muted)
                                                }
                                            }.buttonStyle(.plain)
                                        }
                                    }
                                }
                                ForEach(matches) { match in
                                    Button {
                                        guard workspace.local?.generation == library.generation,
                                              workspace.selected?.id == articleID,
                                              workspace.jobs?.organization.entries[match.id]?.folded != true else { return }
                                        showing = false
                                        workspace.open(match.item)
                                    } label: {
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(match.item.kind + " · " + match.item.title)
                                                .foregroundStyle(prefs.accent)
                                            Text(match.reason).font(.caption).foregroundStyle(Theme.muted)
                                        }.multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                                    }.buttonStyle(.plain)
                                }
                            }.padding(16)
                        }.frame(width: 340, height: min(360, CGFloat(82 * matches.count + 120 * reviewed.count + (prefs.layout.related ? 210 : 60))))
                    }
            }
        }
        .task(id: library.generation) {
            guard let result = try? await index.graph(for: library),
                  !Task.isCancelled, workspace.local?.generation == library.generation else { return }
            relations = result
            generation = library.generation
        }
        .task(id: "\(library.generation)-\(articleID)-\(prefs.layout.related)") {
            reviewed = []
            guard prefs.layout.related else { return }
            let location = library.location, id = articleID
            let rows = await Task.detached(priority:.utility) { () -> [BrainRelated.Match] in
                guard let notes = try? ResearchArchive.load(in:ResearchFiles.folder(location)) else { return [] }
                return BrainRelated.relations(id,notes:notes)
            }.value
            guard !Task.isCancelled, workspace.local?.generation == library.generation else { return }
            reviewed = rows.filter { preview($0) != nil }
        }
        .onChange(of: articleID) { showing = false }
    }
}
