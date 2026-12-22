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
            // The service reports no participation for an unlisted article, yet an earlier count may remain.
            Text("如果以前参与过人数统计，可以删除留下的计数。").foregroundStyle(Theme.muted)
            Button("退出这篇的人数统计") { model.count(false, reader, on: link) }.disabled(model.busy)
                .publicSceneIdentifier("public.marks.leave", label: "退出人数统计")
        }
    }
}

/// Review and confirmation of one highlight or note, opened from the reader.
struct PublicMarkSheet: View {
    @Bindable var composer: PublicationComposer
    let link: ServiceLink
    let published: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var busy = false
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("公开到这台 Cloud").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                Button(composer.attempted ? "关闭" : "取消发布") { dismiss() }.keyboardShortcut(.cancelAction).disabled(busy)
            }
            Text("公开后，这台 Cloud 的所有成员都能看到正文和公开昵称。原来的私人划线和批注不变。")
                .font(.callout).foregroundStyle(Theme.muted)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let failure { Label(failure, systemImage: "exclamationmark.circle") }
                    if busy { ProgressView("正在处理…").controlSize(.small) }
                    PublicationEditor(composer: composer, link: link, busy: busy, failure: $failure, publish: publish)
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
        busy = true
        failure = nil
        Task {
            let outcome = await composer.publish(on: link)
            busy = false
            switch outcome {
            case .published: published(); dismiss()
            case .refused(let message): failure = message
            case .unknown: failure = "未能确认发布结果。可按原内容再次确认，或关闭后在公共订阅的发布记录「本人历史」里核对。"
            case .discarded: break
            }
        }
    }
}
