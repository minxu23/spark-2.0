import Foundation
import Observation
import SparkCore

/// Holds one unpublished post. Closing it discards every reply that is still on the way.
@MainActor @Observable
final class PublicationComposer {
    enum Step { case closed, choosing, editing, preview }
    enum Outcome: Equatable {
        case published, discarded, unknown
        case refused(String)
    }

    var draft = PublicationDraft()
    private(set) var step: Step = .closed
    private(set) var preview: PublicationDraft.Preview?
    private(set) var copy: PublicationCopy?
    private(set) var choices: [ServiceConnection.Document]?
    /// Set for a highlight or note opened from the reader, which is always an annotation.
    private(set) var isMark = false
    enum PictureState { case loading, ready(PublicPicture), refused, failed }
    private(set) var pictureLimit = 9
    /// Whether the text marks where its pictures belong.
    private(set) var placed = false
    /// Pictures offered with the copy. Positions identify them, because names may differ only in their encoding.
    private(set) var offered: [PublicationCopy.Attachment] = []
    private(set) var pictureStates: [Int: PictureState] = [:]
    /// Attachments that the public text does not show, such as a picture in a private note. Older services do not tell.
    private(set) var loose: Set<Int> = []
    private(set) var picked: Set<Int> = []
    private var loading: Task<Void, Never>?
    var isLoadingPictures: Bool { loading != nil }
    /// The service may already have stored this post. Only the identical request may be sent again.
    private(set) var attempted = false
    private(set) var publishing = false
    /// Explains the last result, also after the page was closed and opened again.
    private(set) var message: String?
    private var generation = UUID()

    var isOpen: Bool { step != .closed }

    /// Something that would be lost. An empty form or a list of choices is not a draft.
    var hasDraft: Bool {
        guard step == .editing || step == .preview else { return false }
        return attempted || isMark || copy != nil
            || [draft.title, draft.text, draft.url].contains { SparkText.hasVisibleText($0) }
    }

    /// Leaving the page keeps a draft for this connection. Replies for anything else are dropped.
    func leave() {
        if !hasDraft { close() }
    }

    func close() {
        generation = UUID()
        draft = PublicationDraft()
        step = .closed
        preview = nil
        copy = nil
        choices = nil
        attempted = false
        publishing = false
        message = nil
        isMark = false
        placed = false
        dropPictures()
    }

    private func dropPictures() {
        loading?.cancel()
        loading = nil
        offered = []
        loose = []
        pictureStates = [:]
        picked = []
    }

    /// The chosen pictures in the order the service listed them, so that a retry is identical.
    var chosen: [Int] { offered.indices.filter(picked.contains) }

    func canPick(_ index: Int) -> Bool {
        guard step == .editing, draft.source != nil, case .ready = pictureStates[index] else { return false }
        return picked.contains(index) || picked.count < pictureLimit
    }

    func pick(_ index: Int, _ on: Bool) {
        guard canPick(index) else { return }
        if on { picked.insert(index) } else { picked.remove(index) }
    }

    /// Loads what other members would receive. A picture without a preview cannot be chosen.
    func loadPictures(on link: ServiceLink) {
        guard loading == nil, let source = draft.source, link.info.canPublishPictures else { return }
        let stamp = generation
        let waiting = offered.indices.filter { index in
            switch pictureStates[index] {
            case nil, .failed: true
            default: false
            }
        }
        waiting.forEach { pictureStates[$0] = .loading }
        loading = Task {
            for index in waiting {
                var state = PictureState.failed
                do { state = .ready(try await link.api.draftPicture(source, name: offered[index].name)) }
                catch let failure as ServiceConnection.Failure where [404, 409, 415].contains(failure.code) { state = .refused }
                catch {}
                guard stamp == generation, draft.source == source else { return }
                pictureStates[index] = state
                // Pictures in the text belong to the article, so they are published unless the author takes them out.
                if case .ready = state, !loose.contains(index), picked.count < pictureLimit { picked.insert(index) }
            }
            loading = nil
        }
    }

    /// Opens a prepared highlight or note for review. Nothing is published yet.
    func annotate(_ value: PublicationDraft) {
        close()
        draft = value
        draft.kind = .annotation
        isMark = true
        step = .editing
    }

    func write() {
        close()
        step = .editing
    }

    func choose() {
        close()
        step = .choosing
    }

    func showPreview() {
        guard step == .editing, !isLoadingPictures else { return }
        var shown = draft
        if placed { shown.text = PublicPlaces.renumbered(draft.text, chosen: chosen) }
        guard SparkText.hasVisibleText(shown.text) else {
            message = "正文里只有图片，且都没有勾选。请填写正文，或勾选图片。"
            return
        }
        guard let value = shown.preview(pictures: chosen.map { offered[$0].name }) else { return }
        preview = value
        message = nil
        step = .preview
    }

    func edit() {
        guard step == .preview, !attempted, !publishing else { return }
        preview = nil
        message = nil
        step = .editing
    }

    /// Documents shared by others also appear in search. Only the member's own may be recommended.
    func search(_ query: String, on link: ServiceLink) async throws {
        let stamp = generation
        let found = try await link.api.search(query.trimmingCharacters(in: .whitespacesAndNewlines))
        guard stamp == generation, step == .choosing else { return }
        choices = found.filter { $0.owner.utf8.elementsEqual(link.info.member.utf8) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    func prepare(_ id: String, on link: ServiceLink) async throws {
        let stamp = generation
        let copy = try await link.api.preparePublication(id: id, placed: link.info.canPlacePictures)
        guard stamp == generation, step == .choosing else { return }
        self.copy = copy
        placed = link.info.canPlacePictures
        pictureLimit = placed ? ServiceAttachments.maximumCount : 9
        draft = PublicationDraft(kind: .clip, title: copy.title, text: copy.text, url: copy.url,
                                 source: PublicationSource(id: id, rev: copy.rev))
        choices = nil
        step = .editing
        if link.info.canPublishPictures { offered = copy.pictures ?? [] }
        if placed {
            let shown = PublicPlaces.numbers(in: copy.text)
            loose = Set(offered.indices.filter { !shown.contains($0 + 1) })
        }
        loadPictures(on: link)
    }

    func publish(on link: ServiceLink) async -> Outcome {
        guard step == .preview, preview != nil, !publishing else { return .discarded }
        let stamp = generation
        publishing = true
        message = nil
        let outcome = await send(on: link)
        guard stamp == generation else { return outcome }
        publishing = false
        switch outcome {
        case .refused(let reason): message = reason
        case .unknown: message = "未能确认发布结果。可按原内容再次确认，或在公共订阅的发布记录「本人历史」里核对。"
        case .published, .discarded: break
        }
        return outcome
    }

    private func send(on link: ServiceLink) async -> Outcome {
        guard let preview else { return .discarded }
        let stamp = generation
        let uncertain = attempted
        attempted = true
        do {
            try await link.api.publish(request: preview.request, kind: preview.kind.rawValue, title: preview.title,
                                       text: preview.text, nickname: preview.nickname, url: preview.url,
                                       source: preview.source, pictures: preview.pictures, anchor: preview.anchor)
            guard stamp == generation else { return .discarded }
            close()
            return .published
        } catch {
            guard stamp == generation else { return .discarded }
            // Without a reason from the service itself, the post may have been stored.
            guard link.info.canUsePublicSources || link.info.canUsePublicMarks, let failure = error as? ServiceConnection.Failure,
                  let reason = failure.reason else { return .unknown }
            switch (failure.code, reason) {
            case (409, "revision_conflict"), (404, "not_found"):
                // The service looks for an earlier post first, so this answer proves that nothing was published.
                let lost = (preview.pictures.isEmpty ? "" : "图片已移除。")
                    + (preview.anchor == nil ? "" : "这条内容只会显示在广场。")
                reopen()
                draft.source = nil
                draft.anchor = nil
                dropPictures()
                return .refused("原文在预览后有修改或已归档，没有发布。" + lost
                    + (isMark ? "请核对下面的正文后再次确认。" : "请重新选择文稿，或核对下面的正文后再次确认。"))
            case (409, "private_notes_unresolved"):
                reopen()
                draft.anchor = nil
                return .refused("这一段里有无法可靠分离的私人批注，没有发布。请核对下面的正文，再次确认后只会显示在广场。")
            case (404, "picture_not_found"), (415, _):
                reopen()
                picked = []
                return .refused("有图片无法公开，整条内容没有发布。已取消全部图片勾选，请重新选择。")
            case (400, "nickname_taken"):
                attempted = false
                return .refused("这个昵称或样子相近的昵称已经有人用了，没有发布。请返回编辑，换一个昵称。")
            case (400, "nickname_reserved"):
                attempted = false
                return .refused("这个昵称像是管理员或官方，没有发布。请返回编辑，换一个昵称。")
            case (400, "nickname_limit"):
                attempted = false
                return .refused("你用过的昵称已经达到上限，没有发布。请返回编辑，沿用以前的昵称，或请管理员处理。")
            case (400, "nickname_invalid"):
                attempted = false
                return .refused("昵称里没有能看见的文字，没有发布。请返回编辑，换一个昵称。")
            case (413, "storage_limit"):
                attempted = false
                return .refused("你的存储空间已满，没有发布。请返回编辑，改短文字或去掉图片，或联系管理员提高上限。")
            case (400, _), (413, _):
                attempted = false
                return .refused("服务没有接受这些内容，没有发布。请返回编辑，检查原文链接和文字。")
            case (409, "request_conflict"):
                return .refused("这次请求已有另一份发布记录。请返回记录刷新核对。")
            case (401, _), (403, _):
                attempted = uncertain
                return .refused(uncertain ? "身份或权限已变化，未能核对上次发布的结果。请核对连接。"
                                          : "身份或权限已变化，没有发布。请核对连接。")
            default:
                return .unknown
            }
        }
    }

    /// Only after the service has confirmed that nothing was stored.
    private func reopen() {
        attempted = false
        preview = nil
        draft.confirmsRights = false
        step = .editing
    }

    static func prepareFailure(_ error: Error) -> String {
        switch (error as? ServiceConnection.Failure)?.reason {
        case "private_notes_unresolved": "文稿里有无法可靠分离的私人批注，没有生成公开副本。可以手工发布一条，只摘录要公开的部分。"
        case "nothing_to_publish": "去掉图片和私人批注后没有可公开的正文。"
        case "text_too_long": "正文太长，超过了这台 Cloud 的上限，不能整篇公开。旧版 Cloud 的上限是 5 万字，更新后是 30 万字。也可以手工发布一条，只摘录要公开的部分。"
        case "not_found": "只能推荐自己的文稿，且文稿未归档。"
        default: "未能生成公开副本，请重试。"
        }
    }
}

/// One unpublished post for each connection, kept until it is published, discarded or disconnected.
@MainActor
final class PublicationDrafts {
    private var composers: [UUID: PublicationComposer] = [:]
    func unpublished(_ session: UUID?) -> Int {
        composers.filter { (session == nil || $0.key == session) && $0.value.hasDraft }.count
    }

    func composer(for link: ServiceLink) -> PublicationComposer {
        if let composer = composers[link.connectionSession] { return composer }
        let composer = PublicationComposer()
        composers[link.connectionSession] = composer
        return composer
    }

    func retain(_ sessions: Set<UUID>) {
        for (session, composer) in composers where !sessions.contains(session) {
            composer.close()
            composers[session] = nil
        }
    }
}
