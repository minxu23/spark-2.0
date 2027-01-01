import SwiftUI

/// One presentation per workspace window, shared by the reader and episode rows.
@MainActor @Observable final class EpisodeSupplementMenu {
    struct Confirmation: Identifiable {
        let id = UUID()
        let action: EpisodeSupplement
        let articleID: String
        let title: String
        let generation: UUID
        let jobs: LibraryJobs
        let target: ModelConnection
        let isArticle: Bool

        var rewrite: Bool { isArticle && action == .summary }
        var role: ModelRole { rewrite ? .quality : action.role }

        var disclosure: String {
            if rewrite { return "将正文和已保存在资料库中的图片识别文字分批发送至 \(target.description) 重写摘要，可能产生费用。" }
            if isArticle { return "将待翻译的原文段落分批发送至 \(target.description)，可能产生费用。" }
            let input = switch action {
            case .summary: "本集字幕或转写正文"
            case .translate: "本集待翻译的原文字幕或转写正文"
            }
            return "将\(input)分批发送至 \(target.description)，用于「\(action.title)」。长节目可能需要多次调用并产生费用。"
        }
    }

    var confirmation: Confirmation?
    private(set) var running: LibraryJobs?
    private(set) var progressLabel = ""
    var result: String?

    func actions(for article: Article, in workspace: Workspace) -> [EpisodeSupplement] {
        guard workspace.isLocal, workspace.jobs != nil else { return [] }
        if article.processingKind != "播客" {
            guard let doc = try? ContentProcessing.Document(article) else { return [] }
            var actions = [EpisodeSupplement]()
            if doc.summaryInput(kind:article.processingKind) != nil { actions.append(.summary) }
            if doc.translationInput(kind:article.processingKind) != nil { actions.append(.translate) }
            return actions
        }
        return EpisodeSupplement.available(article)
    }

    @ViewBuilder func buttons(for article: Article, in workspace: Workspace) -> some View {
        if !actions(for: article, in: workspace).isEmpty, workspace.jobs?.hasServiceWork == true || running != nil {
            // A grey item says nothing of its reason.
            Text("正在处理其他任务，结束后可以用")
        }
        ForEach(actions(for: article, in: workspace), id: \.rawValue) { [self] action in
            Button(article.processingKind != "播客" && action == .summary ? "重写摘要" : action.title, systemImage: action == .summary ? "text.badge.star" : "character.book.closed") {
                self.request(action, articleID: article.id, in: workspace)
            }
            .disabled(workspace.jobs?.hasServiceWork == true || self.running != nil || self.confirmation != nil)
        }
    }

    func request(_ action: EpisodeSupplement, articleID: String, in workspace: Workspace) {
        guard running == nil, confirmation == nil,
              let library = workspace.local, let jobs = workspace.jobs, !jobs.hasServiceWork,
              let article = library.articles.first(where: { $0.id == articleID }),
              actions(for: article, in: workspace).contains(action) else { return }
        result = nil
        let isArticle = article.processingKind != "播客"
        let target = jobs.target(isArticle && action == .summary ? .quality : action.role)
        if !isArticle, target.provider != .local, (try? EpisodeSupplement.Manuscript(article))?.verified != true {
            result = "节目文稿尚未核验，请在「我的 → 内容处理」改用本机模型。"
            return
        }
        guard !target.model.isEmpty else {
            result = "请先在「我的 → 内容处理」填写模型名称。"
            return
        }
        if target.provider == .local {
            start(action, article: article, in: workspace, jobs: jobs, approvedCloud: nil)
        } else {
            confirmation = .init(action: action, articleID: articleID, title: article.title,
                                 generation: library.generation, jobs: jobs, target: target, isArticle: isArticle)
        }
    }

    func confirm(_ request: Confirmation, in workspace: Workspace) {
        guard confirmation?.id == request.id else { return }
        confirmation = nil
        guard running == nil, workspace.jobs === request.jobs, !request.jobs.hasServiceWork,
              request.jobs.target(request.role) == request.target,
              let library = workspace.local, library.generation == request.generation,
              let article = library.articles.first(where: { $0.id == request.articleID }),
              actions(for: article, in: workspace).contains(request.action) else {
            result = "节目、模型或任务状态已变化，请从菜单重新操作。"
            return
        }
        start(request.action, article: article, in: workspace, jobs: request.jobs, approvedCloud: request.target)
    }

    private func start(_ action: EpisodeSupplement, article: Article, in workspace: Workspace,
                       jobs: LibraryJobs, approvedCloud: ModelConnection?) {
        guard let location = workspace.local?.location, jobs.accepts(location) else {
            result = "当前资料库暂不可处理，请稍后重试。"
            return
        }
        jobs.importSummary = ""
        progressLabel = "\(action.title)中 · \(article.title)"
        running = jobs
        if article.processingKind == "播客" {
            jobs.supplement(action, article: article, workspace: workspace, approvedCloud: approvedCloud)
        } else {
            jobs.processArticle(action,article:article,workspace:workspace,approval:approvedCloud)
        }
        finishIfIdle()
    }

    func finishIfIdle() {
        guard let jobs = running, !jobs.busy else { return }
        result = jobs.importSummary.isEmpty ? "任务已结束，请检查节目文稿。" : jobs.importSummary
        running = nil
    }
}
