import Foundation
import Observation
import SparkCore
import SwiftUI

/// Counts and public notes beside the member's own copy of a public article.
struct PublicMarks: Decodable, Sendable, Equatable {
    struct Count: Decodable, Sendable, Equatable { let paragraph, count: Int }
    struct Note: Decodable, Identifiable, Sendable, Equatable {
        let id, text, nickname: String
        let created: Int
        /// Missing when the paragraph was edited or appears more than once.
        let paragraph: Int?
        let mine: Bool

        /// The quoted paragraph is already on screen when the note stands beside it.
        var remark: String {
            guard paragraph != nil else { return text }
            let rest = text.components(separatedBy: "\n").drop { $0.hasPrefix(">") }.joined(separator: "\n")
            let clean = rest.trimmingCharacters(in: .whitespacesAndNewlines)
            return clean.isEmpty ? "划线" : clean
        }
    }
    let listed, counting: Bool
    let counts: [Count]
    let notes: [Note]

    /// Every position must exist in the text on screen. One that does not means the two texts differ.
    func fits(_ paragraphs: Int) -> Bool {
        let places = 0..<paragraphs
        return Set(counts.map(\.paragraph)).count == counts.count
            && counts.allSatisfy { places.contains($0.paragraph) && $0.count > 0 }
            && notes.allSatisfy { $0.paragraph.map(places.contains) ?? true }
    }

    func count(at paragraph: Int) -> Int { counts.first { $0.paragraph == paragraph }?.count ?? 0 }
    func notes(at paragraph: Int) -> [Note] { notes.filter { $0.paragraph == paragraph } }
    var loose: [Note] { notes.filter { $0.paragraph == nil } }
    var places: [Int] { Set(counts.map(\.paragraph) + notes.compactMap(\.paragraph)).sorted() }
}

struct PublicQuote: Decodable, Sendable {
    let title, quote, url: String
    let listed: Bool
}

extension ServiceConnection {
    func publicMarks(kind: String, id: String) async throws -> PublicMarks {
        try await call("public_marks", ["kind": kind, "id": id])
    }

    /// The same revision of an opened document, in the paragraphs that public marks refer to.
    func publicArticle(_ document: Document) async throws -> PersonalReader {
        let item: PersonalReader = try await call("reader", ["kind": "doc", "id": document.id])
        guard item.matches(.init(kind: "doc", id: document.id, rev: document.rev)) else { throw Failure(code: 409) }
        return item
    }

    func countPublicly(_ on: Bool, kind: String, id: String) async throws -> PublicMarks {
        try await call("public_count", ["kind": kind, "id": id, "count": on])
    }

    func preparePublication(anchor: PublicationAnchor) async throws -> PublicQuote {
        let place: [String: Any] = ["kind": anchor.kind, "id": anchor.id, "rev": anchor.rev, "paragraph": anchor.paragraph]
        let quote: PublicQuote = try await call("publication_prepare", ["anchor": place])
        guard SparkText.hasVisibleText(quote.quote) else { throw Failure(code: 0) }
        return quote
    }
}

/// Runs apart from reading and saving, so a failure here never clears the reader.
@MainActor @Observable
final class PublicMarksModel {
    enum Problem: Equatable { case failed, moved }

    private(set) var marks: PublicMarks?
    private(set) var problem: Problem?
    private(set) var notice = ""
    private(set) var busy = false
    private var generation = UUID()

    static func available(_ reader: PersonalReader, _ link: ServiceLink) -> Bool {
        link.info.canUsePublicMarks && reader.owner?.utf8.elementsEqual(link.info.member.utf8) == true
    }

    func reset() {
        generation = UUID()
        marks = nil
        problem = nil
        notice = ""
        busy = false
    }

    func load(_ reader: PersonalReader, on link: ServiceLink) {
        guard !busy else { return }
        notice = ""
        run(reader, link) { [self] stamp in await refresh(reader, link, stamp) }
    }

    func count(_ on: Bool, _ reader: PersonalReader, on link: ServiceLink) {
        guard marks != nil, !busy else { return }
        notice = ""
        run(reader, link) { [self] stamp in
            do {
                let reply = try await link.api.countPublicly(on, kind: reader.kind, id: reader.id)
                guard stamp == generation else { return }
                guard reply.counting == on else { throw ServiceConnection.Failure(code: 0) }
                notice = on ? "已参与这篇的人数统计。" : "已退出，我的计数已删除。"
                await show(reply, reader, link, stamp)
            } catch {
                guard stamp == generation else { return }
                let gone = (error as? ServiceConnection.Failure)?.reason == "not_public"
                notice = gone ? "这篇文章已不在公共目录，不能参与。" : "设置结果没有确认，请核对下面重新读取的状态。"
                await refresh(reader, link, stamp)
            }
        }
    }

    /// Returns a draft for review. Nothing is published, and a changed text gives no draft.
    func draft(_ mark: PersonalReader.Mark, _ reader: PersonalReader, on link: ServiceLink) async -> PublicationDraft? {
        guard Self.available(reader, link), marks != nil, !busy, mark.section == "body",
              reader.marks.contains(mark), reader.lines("body").indices.contains(mark.paragraph) else { return nil }
        let stamp = generation
        busy = true
        notice = ""
        defer { if stamp == generation { busy = false } }
        let anchor = PublicationAnchor(kind: reader.kind, id: reader.id, rev: reader.rev, paragraph: mark.paragraph)
        do {
            let value = try await link.api.preparePublication(anchor: anchor)
            guard stamp == generation else { return nil }
            let quote = value.quote.components(separatedBy: "\n").map { "> " + $0 }.joined(separator: "\n")
            return PublicationDraft(kind: .annotation, title: value.title,
                                    text: mark.note.isEmpty ? quote : quote + "\n\n" + mark.note,
                                    url: value.url, anchor: value.listed ? anchor : nil)
        } catch {
            guard stamp == generation else { return nil }
            switch (error as? ServiceConnection.Failure)?.reason {
            case "private_notes_unresolved": notice = "这一段里有无法可靠分离的私人批注，没有生成公开内容。"
            case "revision_conflict": moved()
            default: notice = "未能生成公开内容，请重试。"
            }
            return nil
        }
    }

    private func run(_ reader: PersonalReader, _ link: ServiceLink, _ action: @escaping @MainActor (UUID) async -> Void) {
        guard Self.available(reader, link) else { return }
        let stamp = generation
        busy = true
        Task {
            await action(stamp)
            if stamp == generation { busy = false }
        }
    }

    private func refresh(_ reader: PersonalReader, _ link: ServiceLink, _ stamp: UUID) async {
        do {
            let reply = try await link.api.publicMarks(kind: reader.kind, id: reader.id)
            guard stamp == generation else { return }
            await show(reply, reader, link, stamp)
        } catch {
            guard stamp == generation else { return }
            marks = nil
            problem = .failed
        }
    }

    /// The reply names paragraphs by number but not the version they belong to. Read the text once more
    /// and show the numbers only when it is still the text on screen.
    private func show(_ reply: PublicMarks, _ reader: PersonalReader, _ link: ServiceLink, _ stamp: UUID) async {
        do {
            let current: PersonalReader = try await link.api.call("reader", ["kind": reader.kind, "id": reader.id])
            guard stamp == generation else { return }
            guard current.id.utf8.elementsEqual(reader.id.utf8), current.rev == reader.rev,
                  current.body.utf8.elementsEqual(reader.body.utf8), Self.available(current, link),
                  reply.fits(reader.lines("body").count) else { return moved() }
            marks = reply
            problem = nil
        } catch {
            guard stamp == generation else { return }
            marks = nil
            problem = .failed
        }
    }

    private func moved() {
        marks = nil
        problem = .moved
    }
}

/// What others marked in the paragraph on screen.
struct PublicMarksBeside: View {
    let marks: PublicMarks
    let paragraph: Int

    var body: some View {
        let count = marks.count(at: paragraph), notes = marks.notes(at: paragraph)
        VStack(alignment: .leading, spacing: 8) {
            if count > 0 { Text("\(count) 人划过").font(.callout).foregroundStyle(Theme.muted) }
            if !notes.isEmpty {
                Text("公开批注 · \(notes.count)").font(.callout.bold())
                ForEach(notes) { PublicNoteRow(note: $0) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct PublicNoteRow: View {
    let note: PublicMarks.Note

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: note.remark).textSelection(.enabled)
            Text(verbatim: note.nickname + (note.mine ? "（我）" : "") + " · "
                 + Date(timeIntervalSince1970: TimeInterval(note.created))
                    .formatted(.dateTime.year().month().day().locale(Locale(identifier: "zh_CN"))))
                .font(.caption).foregroundStyle(Theme.muted)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.sidebar, in: .rect(cornerRadius: 6))
    }
}

/// Participation, places with public marks, and notes that no longer match a paragraph.
struct PublicMarksPanel: View {
    let model: PublicMarksModel
    let reader: PersonalReader
    let link: ServiceLink
    let go: (Int) -> Void

    var body: some View {
        if PublicMarksModel.available(reader, link) {
            VStack(alignment: .leading, spacing: 8) {
                Divider()
                Text("公开划线").font(.headline)
                if model.busy { ProgressView().controlSize(.small) }
                if !model.notice.isEmpty { Text(model.notice).foregroundStyle(Theme.muted) }
                switch model.problem {
                case .failed:
                    Text("公开划线暂时读取失败。").foregroundStyle(Theme.muted)
                    Button("重试") { model.load(reader, on: link) }.disabled(model.busy)
                case .moved:
                    Text("原文已更新，段落位置无法对应。请关闭后重新打开资料。").foregroundStyle(Theme.muted)
                case nil:
                    if let marks = model.marks { content(marks) }
                }
            }
            .font(.callout)
        }
    }

    @ViewBuilder private func content(_ marks: PublicMarks) -> some View {
        if marks.listed {
            Text(marks.counting ? "我已参与这篇的人数统计" : "我未参与这篇的人数统计")
            Text(marks.counting
                 ? "这篇文章里我划线或批注的段落会计入「几人划过」。退出后立即删除我的计数，私人划线保留。"
                 : "参与后，我在正文里划线或批注的段落会计入「几人划过」，以后的修改也会同步。其他成员只看到人数，看不到是谁，也看不到批注内容。成员很少时，别人可能猜到是谁。")
                .foregroundStyle(Theme.muted)
            Button(marks.counting ? "退出这篇的人数统计" : "参与这篇的人数统计") {
                model.count(!marks.counting, reader, on: link)
            }
            .disabled(model.busy)
            .publicSceneIdentifier("public.marks.count", label: "人数统计")
            if !marks.places.isEmpty {
                Menu("有公开划线的段落 · \(marks.places.count)") {
                    ForEach(marks.places, id: \.self) { place in Button("第 \(place + 1) 段") { go(place) } }
                }
            }
            if !marks.loose.isEmpty {
                DisclosureGroup("未能对应到段落的公开批注 · \(marks.loose.count)") {
                    ForEach(marks.loose) { PublicNoteRow(note: $0) }
                }
            }
        } else {
            Text("这篇文章不在公共目录中，没有公开划线。").foregroundStyle(Theme.muted)
            // The source may have been removed after this member joined.
            if marks.counting {
                Text("我以前参与过这篇的人数统计，计数还保留着。退出后立即删除。").foregroundStyle(Theme.muted)
                Button("退出这篇的人数统计") { model.count(false, reader, on: link) }.disabled(model.busy)
                    .publicSceneIdentifier("public.marks.leave", label: "退出人数统计")
            }
        }
    }
}

/// An article collected from the public directory, with what others marked beside its paragraphs.
struct PublicArticleSheet: View {
    let document: ServiceConnection.Document
    let link: ServiceLink
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var reader: PersonalReader?
    @State private var model = PublicMarksModel()
    @State private var failed = false
    @State private var attempt = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(verbatim: document.title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("返回") { dismiss() }.keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("public.sheet.back")
            }
            Text("已收录 · 仅自己可见").font(.callout).foregroundStyle(Theme.muted)
                .publicSceneIdentifier("public.sheet.status", label: "已收录 · 仅自己可见")
            if failed {
                HStack {
                    Text("公开划线暂时读取失败。").foregroundStyle(Theme.muted)
                    Button("重试") { attempt += 1 }
                }.font(.callout)
            }
            ScrollViewReader { proxy in
                HStack(alignment: .top, spacing: 18) {
                    ScrollView { text }
                    if let reader, PublicMarksModel.available(reader, link) {
                        Divider()
                        ScrollView {
                            PublicMarksPanel(model: model, reader: reader, link: link) { place in
                                withAnimation(reduceMotion ? nil : .default) { proxy.scrollTo(place, anchor: .top) }
                            }
                        }.frame(width: 220)
                    }
                }
            }
        }
        .padding(26).frame(width: 760, height: 560)
        .background(Theme.paper).foregroundStyle(Theme.ink)
        .tint(PaletteSelection.app.value.controlColor)
        .task(id: attempt) { await load() }
        .onDisappear { model.reset() }
    }

    @ViewBuilder private var text: some View {
        if let reader {
            let lines = reader.lines("body")
            LazyVStack(alignment: .leading, spacing: 14) {
                ForEach(lines.indices, id: \.self) { index in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(verbatim: lines[index]).textSelection(.enabled).lineSpacing(4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if let marks = model.marks, marks.places.contains(index) {
                            PublicMarksBeside(marks: marks, paragraph: index)
                                .publicSceneIdentifier("public.article.marks.\(index)", label: "公开划线")
                        }
                    }.id(index)
                }
            }
        } else {
            Text(verbatim: document.body ?? "").textSelection(.enabled).lineSpacing(4)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func load() async {
        guard link.info.canUsePublicMarks else { return }
        failed = false
        do {
            let item = try await link.api.publicArticle(document)
            try Task.checkCancellation()
            reader = item
            model.load(item, on: link)
        } catch {
            // The text that is already open stays readable.
            if !Task.isCancelled { failed = true }
        }
    }
}

/// Review and confirmation of one highlight or note, opened from the reader.
struct PublicMarkSheet: View {
    @Bindable var composer: PublicationComposer
    let link: ServiceLink
    let published: () -> Void
    @Environment(\.dismiss) private var dismiss
    private var busy: Bool { composer.publishing }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("公开到这台 Cloud").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                PublicationDiscardButton(composer: composer) { dismiss() }
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction).disabled(busy)
                    .help("草稿会保留到断开连接为止")
                    .publicSceneIdentifier("public.draft.close", label: "关闭并保留草稿")
            }
            Text("公开后，这台 Cloud 的所有成员都能看到正文和公开昵称。原来的私人划线和批注不变。")
                .font(.callout).foregroundStyle(Theme.muted)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let message = composer.message { Label(message, systemImage: "exclamationmark.circle") }
                    if busy { ProgressView("正在处理…").controlSize(.small) }
                    PublicationEditor(composer: composer, link: link, busy: busy, publish: publish)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .id(composer.preview?.request ?? "draft")
        }
        .padding(20)
        .frame(width: 500, height: 510)
        .background(Theme.paper)
        .foregroundStyle(Theme.ink)
        .interactiveDismissDisabled(busy)
    }

    private func publish() {
        guard !busy, composer.step == .preview else { return }
        Task {
            guard await composer.publish(on: link) == .published else { return }
            published()
            dismiss()
        }
    }
}
