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

struct ResultRow: View {
    let workspace: Workspace
    let article: Article
    var picking = false
    @State private var hovered = false
    @Environment(ReaderPreferences.self) private var prefs

    private var tint: Color {
        switch article.kind {
        case "会议","播客": Theme.gold
        case "论文": Theme.muted
        default: prefs.green ? prefs.accent : Theme.muted
        }
    }
    var body: some View {
        HStack(spacing: 18) {
            Button {
                workspace.select(article)
                if workspace.route.space == .library && workspace.libraryScope == "我的笔记" && !workspace.isLocal {
                    workspace.route.inspector = .notes
                }
            } label: {
                HStack(spacing: 14) {
                    Text(article.kind).font(.system(size: 12, weight: .medium)).foregroundStyle(tint)
                        .frame(minWidth: 44, minHeight: 31)
                        .background(Theme.sidebar, in: .rect(cornerRadius: 7))
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(article.title).font(.system(size: 17, weight: .bold))
                                .foregroundStyle(hovered ? prefs.accent : Theme.ink)
                                .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 4)
                            Text(article.dateLabel).font(.system(size: 12)).foregroundStyle(Theme.muted).fixedSize()
                        }
                        HStack(spacing: 8) {
                            if article.id == "diffusion" {
                                Text("林溪 分享 · 可在本机复盘").foregroundStyle(prefs.accent)
                            }
                            Text(article.summary).foregroundStyle(Theme.muted)
                        }
                        .font(.system(size: 13)).lineLimit(1).offset(y: -0.5)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 79.6, alignment: .leading)
                .contentShape(Rectangle())
            }.buttonStyle(.plain).help(article.source)
            if picking { MaterialButton(workspace: workspace, article: article) }
        }
        .background {
            RoundedRectangle(cornerRadius: 6).fill(Theme.ink.opacity(hovered ? 0.05 : 0))
                .padding(.horizontal, -12).padding(.vertical, 3)
        }
        .onHover { hovered = $0 }
        Rectangle().fill(Theme.rule).frame(height: 1)
    }
}

struct ContinueReading: View {
    let workspace: Workspace
    var featured = false
    var compact = false
    @Environment(ReaderPreferences.self) private var prefs
    var body: some View {
        let article = workspace.continuation ?? workspace.resumeArticle
        let progress = workspace.progress[article.id] ?? 0
        Button {
            workspace.open(article, paragraph: workspace.readPositions[article.id] ?? (article.id == "grid" ? 1 : 0))
        } label: {
            VStack(alignment: .leading, spacing: compact ? 20 : 16.5) {
                Text("继续阅读").font(.system(size: compact ? 13 : 16, weight: .bold))
                    .foregroundStyle(compact ? Theme.muted : Theme.ink)
                if !compact {
                    Text(article.source).font(.system(size: 13)).foregroundStyle(Theme.muted).padding(.top, 5)
                }
                Text(article.title).font(.system(size: compact ? 14 : featured ? 26 : 16, weight: .bold)).tracking(compact ? 0 : 0.16)
                    .layoutPriority(1)
                    .lineSpacing(4).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                GeometryReader { geo in
                    Capsule().fill(Theme.rule).overlay(alignment: .leading) {
                        Capsule().fill(prefs.signal).frame(width: geo.size.width * CGFloat(progress) / 100)
                    }
                }.frame(height: 4)
                Text(workspace.progress[article.id] == nil ? "打开上次阅读的资料 →" : "已读 \(progress)%　·　接着读 →").font(.system(size: 13)).foregroundStyle(Theme.muted)
                    .padding(.top, compact ? -13 : -10)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}
