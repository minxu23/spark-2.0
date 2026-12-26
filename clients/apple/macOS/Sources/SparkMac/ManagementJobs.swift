import AppKit
import SparkCore
import SwiftUI
import UniformTypeIdentifiers

struct ManagementJobs: View {
    let workspace: Workspace
    let present: (ProfilePanel) -> Void
    let back: () -> Void
    var backTitle = "我的"

    @State private var choosingLocation = false
    @State private var showingHistory = false

    var body: some View {
        ManagementLayout("任务中心", detail: locationName, backTitle: backTitle, back: back) {
            ManagementHeading("任务分配")
            ManagementRow("新建转写任务", subtitle: "选择本机、Spark Team 或云端",
                          symbol: "plus", id: "management.jobs.new") {
                choosingLocation = true
            }
            needsAttention
            completed
        } rail: {
            ManagementHeading("后台运行")
            Text("本机关机期间暂停执行本机任务。已提交的远端任务可在原执行位置查看。")
                .font(.callout).foregroundStyle(Theme.muted)
                .lineSpacing(4).fixedSize(horizontal: false, vertical: true)
            Button("最近操作", systemImage: "clock.arrow.circlepath") { showingHistory = true }
                .buttonStyle(.plain).font(.callout)
                .accessibilityIdentifier("management.jobs.history")
        }
        .onAppear {
            if let jobs = workspace.jobs, !jobs.hasServiceWork { jobs.readOutcomes() }
        }
        .confirmationDialog("选择执行位置", isPresented: $choosingLocation, titleVisibility: .visible) {
            Button("本机 · 选择音视频…", action: chooseMedia)
                .disabled(workspace.local == nil || workspace.jobs?.hasServiceWork != false)
            if workspace.services.contains(where: { $0.info.episode }) {
                Button("Spark Team 或云端 · 选择连接…") { present(.tasks) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            if workspace.local == nil && !workspace.services.contains(where: { $0.info.episode }) {
                Text("请先打开本机资料库，或连接支持转写的服务。")
            } else if workspace.jobs?.hasServiceWork == true {
                Text("本机任务正在运行。")
            }
        }
        .sheet(isPresented: $showingHistory) {
            ProfilePanelFrame(title: "最近操作", id: "management.jobs.history.title") {
                if let jobs = workspace.jobs, !jobs.log.isEmpty || !jobs.organization.history.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(jobs.organization.history) { change in
                                Text(verbatim: "\(change.date.formatted()) · \(change.action)")
                            }
                            let records = jobs.log
                            ForEach(records.indices, id: \.self) { index in
                                Text(verbatim: records[index])
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                    }.frame(height: 280)
                } else {
                    empty("暂无本机操作记录。")
                }
            }.frame(width: 480)
        }
    }

    private var locationName: String {
        workspace.local.map { $0.location.folder.lastPathComponent }
            ?? (workspace.services.isEmpty ? "未打开资料库" : "远端服务")
    }

    @ViewBuilder private var needsAttention: some View {
        ManagementHeading("需要处理").padding(.top, 28)
        if let jobs = workspace.jobs {
            let active = jobs.busy ? jobs.currentFeed : nil
            let pending = Set(jobs.unfinished.map(\.id))
            let attention = jobs.subscriptions.filter { $0.failed == true || pending.contains($0.id) }
            if jobs.hasServiceWork {
                ManagementRow(jobs.translation.running ? "字幕翻译" : "本机任务",
                              subtitle: jobs.subscriptions.first { $0.id == active }?.title ?? locationName,
                              symbol: "checklist", status: "处理中", id: "management.jobs.running") {
                    showingHistory = true
                }
            }
            ForEach(attention.filter { $0.id != active }) { feed in
                ManagementRow(feed.title, subtitle: feedDetail(feed), symbol: "checklist",
                              status: feed.failed == true ? "失败" : "待继续",
                              id: "management.jobs.pending." + feed.id.uuidString) {
                    openSubscription(feed, in: jobs, showResults: feed.failed == true)
                }
            }
            if !jobs.hasServiceWork && attention.isEmpty { empty("没有需要处理的本机任务。") }
        } else {
            empty("暂无本机任务。")
        }
        if workspace.services.contains(where: { $0.info.role != "guest" }) {
            ManagementRow("远端任务", subtitle: "刷新进度、查看成果和可用操作",
                          symbol: "checklist", id: "management.jobs.remote") {
                present(.tasks)
            }
        }
    }

    @ViewBuilder private var completed: some View {
        ManagementHeading("已完成").padding(.top, 28)
        let localArticles = workspace.local?.articles ?? []
        let brief = latestEdition(in: localArticles, kind: "简报", weekly: false)
        let review = latestEdition(in: localArticles, kind: "报告", weekly: true)
        if let brief { editionRow(brief, title: "简报已生成", symbol: "sun.horizon") }
        if let review { editionRow(review, title: "阅读复盘", symbol: "clock.arrow.circlepath") }

        if let jobs = workspace.jobs {
            let pending = Set(jobs.unfinished.map(\.id))
            let updated = jobs.subscriptions.filter {
                $0.failed != true && $0.lastChecked != nil && $0.id != jobs.currentFeed && !pending.contains($0.id)
            }.sorted { ($0.lastChecked ?? .distantPast) > ($1.lastChecked ?? .distantPast) }
            if brief == nil && review == nil { empty("暂无已生成的本机简报或复盘。") }
            if !updated.isEmpty { ManagementHeading("最近检查的订阅").padding(.top, 28) }
            ForEach(updated) { feed in
                ManagementRow(feed.title, subtitle: feedDetail(feed), symbol: "arrow.clockwise",
                              id: "management.jobs.completed." + feed.id.uuidString) {
                    openSubscription(feed, in: jobs)
                }
            }
        } else {
            empty("暂无已生成的本机简报或复盘。")
        }
    }

    private func latestEdition(in articles: [Article], kind: String, weekly: Bool) -> Article? {
        articles.compactMap { article -> (Article, String)? in
            guard article.kind == kind, article.source == "本机摘录",
                  let day = PeriodicReview.editionStamp(article.title, weekly: weekly) else { return nil }
            return (article, day)
        }.max { $0.1 < $1.1 }?.0
    }

    private func editionRow(_ article: Article, title: String, symbol: String) -> some View {
        let published = article.meta.published?.dayAndClock
        return ManagementRow(title, subtitle: (published ?? article.title) + " · " + locationName, symbol: symbol,
                      id: "management.jobs.edition." + article.id) {
            workspace.open(article)
        }
    }

    private func feedDetail(_ feed: Subscription) -> String {
        let checked = feed.failed == true ? nil : feed.lastChecked?.formatted()
        return [locationName, feed.result, checked].compactMap { $0 }
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func empty(_ message: String) -> some View {
        Text(message).font(.callout).foregroundStyle(Theme.muted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 16)
    }

    private func openSubscription(_ feed: Subscription, in jobs: LibraryJobs, showResults: Bool = true) {
        guard workspace.jobs === jobs, jobs.service.active else { return }
        if !jobs.busy {
            jobs.importSummary = ""
            jobs.presentedFeeds = showResults ? [feed.id] : []
        }
        workspace.tools("订阅")
    }

    private func chooseMedia() {
        guard let library = workspace.local, let jobs = workspace.jobs,
              jobs.accepts(library.location) else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = Transcription.pickable
        guard panel.runModal() == .OK, let file = panel.url,
              workspace.jobs === jobs, workspace.local?.location == library.location else { return }
        jobs.run([], workspace: workspace, media: file)
    }
}
