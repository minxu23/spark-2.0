import Foundation
import Darwin

/// Only generated, content-addressed captions are eligible. A Markdown file
/// cannot grant access to arbitrary text files alongside the user's notes.
enum TranscriptEvidence {
    static func permitted(_ path: String) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        guard ["vtt", "srt", "txt"].contains(ext) else { return true }
        let parts = path.components(separatedBy: "/")
        let parent = parts.dropLast()
        let allowed = parent.last == "attachments" ||
            parent.suffix(2).elementsEqual(["attachments", "subtitles"])
        return allowed &&
            parts.last?.wholeMatch(of: /[0-9a-f]{64}\.spark\.(?:vtt|srt|txt)/) != nil
    }

    static func reference(_ text: String) -> String? {
        guard let field = MarkdownIdentity(text).transcriptLine,
              let colon = field.firstIndex(of: ":"),
              let path = try? JSONDecoder().decode(String.self, from: Data(field[field.index(after: colon)...].utf8)),
              path.wholeMatch(of: /attachments\/(?:subtitles\/)?[0-9a-f]{64}\.spark\.(?:vtt|srt|txt)/) != nil else { return nil }
        return path
    }

    static func read(_ article: Article, in library: LocalLibrary) async -> String? {
        guard article.kind == "播客" || article.kind == "会议" else { return nil }
        for doc in article.documents {
            guard let source = article.originals[doc.path], let link = reference(source),
                  let path = LibraryAsset.resolve(link, from: doc.path),
                  let asset = library.asset(path) else { continue }
            return verifiedText(asset)
        }
        return nil
    }

    static func verifiedText(_ asset: LibraryAsset) -> String? {
        let path = asset.path
        guard ["vtt", "srt", "txt"].contains((path as NSString).pathExtension.lowercased()), permitted(path) else { return nil }
        do {
            let (file, size) = try asset.openVerified(limit: 8 * 1024 * 1024)
            defer { try? file.close() }
            guard let bytes = try file.read(upToCount: Int(size) + 1), bytes.count == size,
                  OfflineCapture.Asset(data: bytes, ext: (path as NSString).pathExtension, episodeTranscript: true).name == (path as NSString).lastPathComponent
            else { return nil }
            return String(validating: bytes, as: UTF8.self)
        } catch { return nil }
    }
}
