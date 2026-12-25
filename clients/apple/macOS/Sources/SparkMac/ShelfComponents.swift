import SwiftUI

struct SectionTabs: View {
    @Environment(ReaderPreferences.self) private var prefs
    let categories: [String]
    @Binding var choice: String
    var inset: CGFloat = 10
    var publicSceneIDs: [String: String] = [:]
    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: inset == 12 ? 5 : 4) {
                ForEach(categories, id: \.self) { kind in
                    let on = kind == choice
                    Button {
                        choice = kind
                    } label: {
                        Text(kind).font(.system(size: 14, weight: on ? .semibold : .regular))
                            .foregroundStyle(on ? prefs.accent : Theme.ink)
                            .frame(minHeight: 38)
                            .overlay(alignment: .bottom) {
                                if on { Rectangle().fill(prefs.signal).frame(height: 2) }
                            }
                            .padding(.horizontal, inset).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                    .publicSceneIdentifier(publicSceneIDs[kind], label: kind)
                }
            }
        }.scrollIndicators(.hidden).fixedSize(horizontal: false, vertical: true)
    }
}

struct MaterialButton: View {
    let workspace: Workspace
    let article: Article
    @Environment(ReaderPreferences.self) private var prefs
    var body: some View {
        let added = workspace.selection.contains(article.id)
        let label = added ? "从本次复盘移除" : "加入本次复盘"
        Button {
            workspace.toggleMaterial(article)
        } label: {
            Image(systemName: added ? "checkmark" : "plus")
                .foregroundStyle(added ? prefs.accent : Theme.muted)
                .frame(width: 29, height: 29)
                .background(added ? Theme.soft : .clear, in: Circle())
                .overlay { Circle().stroke(added ? prefs.signal : Theme.rule) }
                .contentShape(Rectangle())
        }.buttonStyle(.plain).help(label).accessibilityLabel(label + "，" + article.title)
    }
}
