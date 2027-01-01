import SparkCore
import SparkMobile
import SwiftUI

/// Keep the original episode and personal state when the reader starts following the series.
struct SoloJoinBar: View {
    let page: ReaderPage
    let feeds: Subscriptions
    let manage: () -> Void
    @StudyLanguage private var t
    @State private var adding = false
    private var show: String? {
        let link = page.state.link.flatMap { URL(string: $0) } ?? page.original
        guard let url = link, url.scheme == "https", url.user == nil, url.password == nil else { return nil }
        return SubscriptionPaneIntake.podcastShow(for: url)
    }
    private var source: Feed? {
        let podcasts = feeds.feeds.filter { $0.kind == "播客" }
        if let show {
            let id = URL(string: show)?.lastPathComponent
            return podcasts.first { feed in
                guard let address = URL(string: feed.address),
                      address.host()?.lowercased() == "podcasts.apple.com" else { return false }
                return address.lastPathComponent == id
            }
        }
        let matches = podcasts.filter { $0.title == page.state.source }
        return matches.count == 1 ? matches.first : nil
    }

    var body: some View {
        HStack {
            if let source {
                Text(verbatim: source.group.isEmpty ? t("已订阅", "Subscribed") : source.group)
            } else if show != nil {
                Text(t("单集收录", "Saved episode"))
            }
            Spacer()
            if source == nil, show != nil {
                Button(t("订阅节目", "Follow show")) { adding = true }
                    .buttonStyle(RoomyButton()).foregroundStyle(Color.tone(.accent))
            } else {
                Button(t("管理订阅", "Subscriptions"), action: manage).buttonStyle(RoomyButton())
            }
        }
        .foregroundStyle(Color.tone(.muted))
        .font(.subheadline).frame(minHeight: 48)
        .sheet(isPresented: $adding) {
            if let show, page.isLocal, source == nil {
                FollowPodcast(feeds: feeds, show: show, name: page.state.source ?? "")
            }
        }
        .onChange(of: page.item.key) { adding = false }
        .onChange(of: source?.id) { adding = false }
    }
}

/// Save the confirmed show only. The existing single, its progress and notes stay in place.
struct FollowPodcast: View {
    let feeds: Subscriptions
    let show: String
    let name: String
    @Environment(\.sparkForm) private var form
    @Environment(MobileSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    @StudyLanguage private var t
    @State private var problem: String?
    @State private var confirming = false
    @State private var connection: SessionGeneration?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(t("订阅这档节目？", "Follow this show?")).font(.headline)
                    Spacer()
                    Button { dismiss() } label: { Image(systemName: "xmark").frame(width: 44, height: 44) }
                        .accessibilityLabel(t("关闭", "Close")).disabled(confirming)
                }
                Text(verbatim: name.isEmpty ? "Apple Podcasts" : name).font(.title3.weight(.medium))
                Text(t("已收录的单集、笔记和进度都会保留。订阅后，新节目会直接进书架。", "Keep saved episodes, notes and progress. New episodes go straight to your library."))
                    .font(.subheadline).foregroundStyle(Color.tone(.muted))
                if let problem { Note(text: problem) }
                Button(confirming ? t("正在核对…", "Checking…") : t("确认订阅", "Follow")) {
                    guard let id = session.current?.id, session.current?.isLocal == true, feeds === session.subscriptions else { return }
                    problem = nil
                    connection = id
                    confirming = true
                }
                .buttonStyle(SubscriptionAction()).disabled(confirming)
                Button(t("暂不订阅", "Not now")) { dismiss() }.buttonStyle(RoomyButton()).disabled(confirming)
            }
            .padding(.horizontal, 22).padding(.vertical, 8)
        }
        .foregroundStyle(Color.tone(.ink))
        .catalogPresentation(in: form, height: 314, detents: [.height(314), .large])
        .interactiveDismissDisabled(confirming)
        .onChange(of: session.current?.id) { dismiss() }
        .task(id: confirming) {
            guard confirming, let connection, connection == session.current?.id else { return }
            defer { confirming = false }
            do {
                let offer = try await feeds.look(show)
                guard !Task.isCancelled, session.current?.id == connection, session.current?.isLocal == true,
                      feeds === session.subscriptions else { return }
                if await feeds.add(offer, title: offer.title, kind: "播客", group: "", start: 0) {
                    dismiss()
                } else { problem = feeds.problem ?? t("请在订阅管理中检查这档节目。", "Check this show in Subscriptions.") }
            } catch { if !Task.isCancelled { problem = error.localizedDescription } }
        }
    }
}
