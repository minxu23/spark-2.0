import SwiftUI

/// The icon on the Home Screen. The same six as on the Mac, 双星 being the app's own.
enum AppIcon: String, CaseIterable, Identifiable {
    case stars, sea, book, stroke, paper, page
    var id: String { rawValue }
    var title: String {
        switch self {
        case .stars: "双星"
        case .sea: "星映海面"
        case .book: "书中光"
        case .stroke: "一笔成星"
        case .paper: "纸上一笔"
        case .page: "翻页见夜空"
        }
    }
    /// What the system calls it. Nil is the app's own.
    var alternate: String? { self == .stars ? nil : "AppIcon-" + rawValue }
}

/// The choice of icon, inside the page of 阅读与外观. The system keeps the choice, so it is read from there.
struct IconChoice: View {
    @State private var chosen = UIApplication.shared.alternateIconName
    @State private var problem: String?

    var body: some View {
        Section {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 12)], spacing: 16) {
                ForEach(AppIcon.allCases) { icon in
                    Button { choose(icon) } label: {
                        VStack(spacing: 6) {
                            Image("Icon-" + icon.rawValue).resizable().frame(width: 60, height: 60)
                                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .padding(3)
                                .overlay { if chosen == icon.alternate { RoundedRectangle(cornerRadius: 17, style: .continuous).strokeBorder(Color.tone(.accent), lineWidth: 2) } }
                            Text(icon.title).font(.meta).foregroundStyle(Color.tone(chosen == icon.alternate ? .ink : .muted)).multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity, alignment: .top)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(chosen == icon.alternate ? .isSelected : [])
                }
            }
            .padding(.vertical, 8)
            if let problem { Text(simplified: problem).font(.meta).foregroundStyle(Color.tone(.warm)) }
        } header: {
            Text("应用图标")
        }
        .listRowBackground(Color.tone(.soft))
    }

    private func choose(_ icon: AppIcon) {
        guard chosen != icon.alternate else { return }
        problem = nil
        UIApplication.shared.setAlternateIconName(icon.alternate) { error in
            Task { @MainActor in
                chosen = UIApplication.shared.alternateIconName
                if error != nil { problem = "没能换图标，请稍后再试。" }
            }
        }
    }
}
