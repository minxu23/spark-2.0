import SparkCore
import SparkMobile
import SwiftUI

/// Settings share the page margin and keep native back navigation on every device.
struct AccountPage<Content: View>: View {
    let title: String
    let content: Content
    @Environment(\.sparkMargin) private var margin

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, margin)
                .padding(.top, 10)
                .padding(.bottom, 30)
        }
        .background(Color.tone(.paper))
        .sparkDetailColumn()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
    }
}

struct AccountGroup<Content: View>: View {
    private let title: String?
    private let content: Content
    @Environment(\.sparkForm) private var form
    @ScaledMetric(relativeTo: .headline) private var headingSize: CGFloat = 17

    init(_ title: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let title {
                Text(title).font(.system(size: headingSize, weight: .semibold))
                    .foregroundStyle(Color.tone(.ink))
                    .frame(minHeight: 45, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
            }
            VStack(alignment: .leading, spacing: 0) { content }
                .padding(.horizontal, form == .duo ? 0 : (form == .pad ? 16 : 10))
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(form == .duo ? Color.clear : Color.tone(.side), in: RoundedRectangle(cornerRadius: 12))
                .clipShape(RoundedRectangle(cornerRadius: form == .duo ? 0 : 12))
        }
    }
}

struct AccountRow: View {
    let label: String
    var icon: String?
    var value: String?
    var color: Color = .tone(.muted)
    var chevron = false
    @ScaledMetric(relativeTo: .subheadline) private var labelSize: CGFloat = 15
    @ScaledMetric(relativeTo: .footnote) private var valueSize: CGFloat = 13
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        HStack(spacing: 10) {
            if let icon {
                Image(systemName: icon).font(.system(size: 18))
                    .foregroundStyle(color).frame(width: 19).accessibilityHidden(true)
            }
            if size.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) { title; detail }
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                title.frame(maxWidth: .infinity, alignment: .leading)
                detail
            }
            if chevron {
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.tone(.muted)).frame(width: 14).accessibilityHidden(true)
            }
        }
        .padding(.vertical, 8)
        .frame(minHeight: 51)
        .overlay(alignment: .bottom) { Rule() }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    private var title: some View {
        Text(label).font(.system(size: labelSize)).foregroundStyle(Color.tone(.ink))
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var detail: some View {
        if let value, !value.isEmpty {
            Text(verbatim: value).font(.system(size: valueSize)).foregroundStyle(Color.tone(.muted))
                .multilineTextAlignment(size.isAccessibilitySize ? .leading : .trailing)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct AccountNote: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(simplified: text).font(.footnote).foregroundStyle(Color.tone(.muted))
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct AccountNotice<Actions: View>: View {
    let text: String
    let actions: Actions

    init(text: String, @ViewBuilder actions: () -> Actions) {
        self.text = text
        self.actions = actions()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(simplified: text).font(.footnote).foregroundStyle(Color.tone(.warm))
            actions
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.tone(.side), in: RoundedRectangle(cornerRadius: 12))
    }
}

struct AccountAboutView: View {
    @StudyLanguage private var t

    var body: some View {
        AccountPage(t("关于 Spark", "About Spark")) {
            AccountGroup {
                AccountRow(label: t("版本", "Version"), value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String)
                if let expiry = Installation.expiry {
                    AccountRow(label: t("这个版本可用到", "This build expires"),
                               value: expiry.formatted(date: .long, time: .shortened))
                }
                NavigationLink {
                    AccountLicensesView()
                } label: {
                    AccountRow(label: t("开源许可", "Open-source licenses"), icon: "doc.text", chevron: true)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("spark.mine.licenses")
            }
            if Installation.expiry != nil {
                AccountNote(t("到期前接上 Mac 重新安装，直接覆盖，不要先删除 App。",
                              "Before expiry, reinstall over the existing app from your Mac."))
            }
        }
    }
}

private struct AccountLicensesView: View {
    @StudyLanguage private var t
    @State private var text: String?

    var body: some View {
        AccountPage(t("开源许可", "Open-source licenses")) {
            if let text {
                if text.isEmpty {
                    AccountNote(t("无法读取许可文件。", "The license files could not be read."))
                } else {
                    Text(verbatim: text).font(.footnote).foregroundStyle(Color.tone(.ink))
                        .textSelection(.enabled)
                        .accessibilityIdentifier("spark.mine.licenses.text")
                }
            } else {
                ProgressView()
            }
        }
        .task {
            text = [contents("LICENSES"), contents("OFL")].filter { !$0.isEmpty }.joined(separator: "\n\n")
        }
    }

    private func contents(_ name: String) -> String {
        Bundle.main.url(forResource: name, withExtension: "txt")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
    }
}

struct AccountDraftsView: View {
    let owners: [Connection]
    @StudyLanguage private var t
    @Environment(MobileSession.self) private var session
    @State private var editor: DocumentEditor?

    var body: some View {
        let pending = owners.filter { !$0.drafts.drafts.isEmpty }
        AccountPage(t("没保存的修改", "Unsaved edits")) {
            if pending.isEmpty {
                AccountNote(t("没有没保存的修改。", "There are no unsaved edits."))
            }
            ForEach(pending, id: \.id) { owner in
                AccountGroup(owner.isLocal ? t("本机资料库", "On-device library") : owner.title) {
                    ForEach(owner.drafts.drafts) { draft in
                        Button { editor = owner.editor(draft.id) } label: {
                            AccountRow(label: draft.title, icon: "square.and.pencil", chevron: true)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .sheet(item: $editor) { EditorView(editor: $0) }
        .onChange(of: session.connection?.id) { editor = nil }
    }
}

struct AccountTrackingView: View {
    let subscriptions: Subscriptions
    let manage: () -> Void
    @StudyLanguage private var t

    var body: some View {
        AccountPage(t("跟踪设置", "Tracking settings")) {
            AccountGroup(t("订阅来源", "Sources")) {
                Toggle(t("打开 Spark 时自动检查", "Check when Spark opens"),
                       isOn: Binding(get: { subscriptions.isAutomatic }, set: { subscriptions.isAutomatic = $0 }))
                    .toggleStyle(.palette).frame(minHeight: 51)
                if let last = subscriptions.lastChecked {
                    AccountRow(label: t("上次检查", "Last checked"), value: last.formatted(date: .abbreviated, time: .shortened))
                }
                Button(action: manage) {
                    AccountRow(label: t("订阅管理", "Subscriptions"), icon: "dot.radiowaves.left.and.right", chevron: true)
                }.buttonStyle(.plain)
            }
            AccountNote(t("自动检查在打开 Spark 时进行。未开启时可在订阅管理中手动刷新。",
                          "Automatic checks run when you open Spark. You can also refresh manually in Subscriptions."))
        }
    }
}
