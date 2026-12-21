import SwiftUI

enum ManagementRoute: Hashable {
    case jobs, sync, subscriptions, square, team(String)

    var isPublic: Bool { self == .subscriptions || self == .square }
}

struct ManagementLayout<Main: View, Rail: View>: View {
    let title: String
    let detail: String
    let backTitle: String
    let back: () -> Void
    let backID: String
    let main: Main
    let rail: Rail

    init(_ title: String, detail: String, backTitle: String, back: @escaping () -> Void,
         backID: String = "profile.back", @ViewBuilder content: () -> Main, @ViewBuilder rail: () -> Rail) {
        self.title = title
        self.detail = detail
        self.backTitle = backTitle
        self.back = back
        self.backID = backID
        self.main = content()
        self.rail = rail()
    }

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width >= 800
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text("‹ " + backTitle).foregroundStyle(Theme.accent)
                        .frame(minHeight: 22).accessibilityHidden(true)
                        .overlay {
                            ProfileRowButton(title: "返回" + backTitle, help: nil, id: backID) { back() }
                        }
                    HStack(alignment: .firstTextBaseline, spacing: 16) {
                        Text(title).font(.system(size: 34, weight: .bold)).layoutPriority(1)
                            .accessibilityAddTraits(.isHeader)
                        Spacer(minLength: 0)
                        Text(detail).foregroundStyle(Theme.muted).multilineTextAlignment(.trailing)
                    }.padding(.top, 20).padding(.bottom, 28)
                    let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 58))
                                      : AnyLayout(VStackLayout(alignment: .leading, spacing: 32))
                    layout {
                        VStack(alignment: .leading, spacing: 0) { main }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        VStack(alignment: .leading, spacing: 16) { rail }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .frame(width: wide ? 238 : nil)
                            .padding(.leading, wide ? 26 : 0)
                            .padding(.top, wide ? 0 : 24)
                            .overlay(alignment: wide ? .leading : .top) {
                                if wide { Theme.rule.frame(width: 1) } else { Theme.rule.frame(height: 1) }
                            }
                    }
                }
                .padding(.horizontal, wide ? 52 : 24).padding(.vertical, wide ? 35 : 24)
                .foregroundStyle(Theme.ink)
            }
        }
    }
}

struct ManagementHeading: View {
    let title: String
    init(_ title: String) { self.title = title }
    var body: some View {
        Text(title).font(.system(size: 17, weight: .semibold)).padding(.bottom, 8)
            .accessibilityAddTraits(.isHeader)
    }
}

struct ManagementRow: View {
    let title: String
    let subtitle: String?
    let symbol: String
    let status: String?
    let id: String
    let action: () -> Void
    @Environment(ReaderPreferences.self) private var prefs

    init(_ title: String, subtitle: String? = nil, symbol: String, status: String? = nil,
         id: String, action: @escaping () -> Void) {
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
        self.status = status
        self.id = id
        self.action = action
    }

    var body: some View {
        ZStack {
            HStack(spacing: 13) {
                Image(systemName: symbol).font(.system(size: 16)).foregroundStyle(prefs.signal)
                    .frame(width: 18).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.system(size: 14, weight: .semibold))
                    if let subtitle { Text(subtitle).font(.system(size: 12)).foregroundStyle(Theme.muted) }
                }
                Spacer(minLength: 0)
                if let status { Text(status).foregroundStyle(prefs.accent).multilineTextAlignment(.trailing) }
                if subtitle != nil {
                    Image(systemName: "chevron.right").font(.system(size: 10)).foregroundStyle(Theme.muted)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 10).frame(minHeight: subtitle == nil ? 40 : 62)
            .accessibilityHidden(true)
            ProfileRowButton(title: title, help: [subtitle, status].compactMap { $0 }.joined(separator: " · "),
                             id: id) { action() }
        }.fixedSize(horizontal: false, vertical: true)
        Theme.rule.frame(height: 1)
    }
}
