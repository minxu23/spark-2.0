import SwiftUI

struct ReaderRelationButton: View {
    let workspace: Workspace
    let library: LocalLibrary
    let articleID: String
    let index: ContentRelationIndex
    @Environment(ReaderPreferences.self) private var prefs
    @State private var relations: ContentRelations?
    @State private var generation: UUID?
    @State private var showing = false

    var body: some View {
        let matches = generation == library.generation
            ? (relations?.related(to: articleID) ?? []).filter { match in
                (prefs.layout.related || match.isExplicit) && ContentRelations.isReadable(match.item) &&
                    ReviewPermission.forArticle(match.item, localLibrary: true) != .readOnly &&
                    workspace.jobs?.organization.entries[match.id]?.folded != true
            } : []
        HStack(spacing: 0) {
            if !matches.isEmpty {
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
                        }.frame(width: 340, height: min(360, CGFloat(82 * matches.count + 60)))
                    }
            }
        }
        .task(id: library.generation) {
            guard let result = try? await index.graph(for: library),
                  !Task.isCancelled, workspace.local?.generation == library.generation else { return }
            relations = result
            generation = library.generation
        }
        .onChange(of: articleID) { showing = false }
    }
}
