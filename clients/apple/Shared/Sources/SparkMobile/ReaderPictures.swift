import Foundation
import SparkCore

extension ReaderPage {
    /// Only articles of this phone. What lies at a service is changed there.
    public var canRemovePictures: Bool { isLocal && item.kind == .doc && connection?.session?.local != nil && document != nil }

    public func removePicture(_ source: String) async {
        guard canRemovePictures, let connection, let library = connection.session?.library, let document else { return }
        let texts = [ReadingSection.summary: document.summary, .body: document.body]
        let places = spots
        do {
            guard let removed = try await library.removePicture(item.id, source) else { return }
            // Pictures are no passages, so each highlight stands in the passage of the same number as before.
            let moved = Self.places(places, from: texts, removing: source, title: document.title)
            connection.store.change(item.key) { record in
                for index in record.highlights.indices {
                    guard let place = moved[record.highlights[index].id] else { continue }
                    record.highlights[index] = record.highlights[index].standing(paragraph: place.paragraph, leaf: place.leaf)
                }
            }
            removedPicture = removed
            pictureProblem = nil
            await connection.changed(.init(kind: .doc, id: item.id), title: removed.title, rev: removed.rev)
        } catch { pictureProblem = "图片没有删掉，请检查剩余空间后重试。" }
    }

    public func restorePicture() async {
        guard let removed = removedPicture, let connection, let library = connection.session?.library, let document else { return }
        let texts = [ReadingSection.summary: document.summary, .body: document.body]
        let places = spots
        do {
            guard let restored = try await library.restorePicture(removed) else {
                removedPicture = nil
                pictureProblem = "这篇之后又改过，不能撤销。"
                return
            }
            removedPicture = nil
            await connection.changed(.init(kind: .doc, id: item.id), title: restored.title, rev: restored.rev)
            if let now = self.document {
                let moved = Self.places(places, from: texts, to: [.summary: now.summary, .body: now.body], title: now.title)
                connection.store.change(item.key) { record in
                    for index in record.highlights.indices {
                        guard let place = moved[record.highlights[index].id] else { continue }
                        record.highlights[index] = record.highlights[index].standing(paragraph: place.paragraph, leaf: place.leaf)
                    }
                }
            }
        } catch { pictureProblem = "没有撤销成功，请重试。" }
    }

    public func forgetRemovedPicture() {
        if let removed = removedPicture, let library = connection?.session?.library { Task { await library.letGo(removed.id) } }
        (removedPicture, pictureProblem) = (nil, nil)
    }

    nonisolated static func places(_ spots: [UUID: Spot], from old: [ReadingSection: String], removing source: String,
                                   title: String) -> [UUID: (paragraph: Int, leaf: Int)] {
        places(spots, from: old, to: old.mapValues { PictureRemoval.removing(source, from: $0) ?? $0 }, title: title)
    }

    /// Where each highlight's passage stands in the new text. Nothing when the passages are not the same ones.
    nonisolated static func places(_ spots: [UUID: Spot], from old: [ReadingSection: String], to new: [ReadingSection: String],
                                   title: String) -> [UUID: (paragraph: Int, leaf: Int)] {
        var result = [UUID: (paragraph: Int, leaf: Int)]()
        for (section, text) in old {
            let before = Passage.all(in: ArticleBlock.parse(text, title: title))
            let after = Passage.all(in: ArticleBlock.parse(new[section] ?? text, title: title))
            guard before.map(\.source) == after.map(\.source) else { continue }
            for (id, spot) in spots {
                guard let index = before.firstIndex(where: { $0.path == spot.path }) else { continue }
                result[id] = (after[index].paragraph, after[index].leaf)
            }
        }
        return result
    }
}
