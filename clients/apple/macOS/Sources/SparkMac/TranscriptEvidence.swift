import Foundation
import Darwin

/// Only generated, content-addressed captions are eligible. A Markdown file
/// cannot grant access to arbitrary text files alongside the user's notes.
enum TranscriptEvidence {
    static func permitted(_ path: String) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        guard ["vtt", "srt", "txt"].contains(ext) else { return true }
        let parts = path.components(separatedBy: "/")
        return parts.dropLast().last == "attachments" &&
            parts.last?.wholeMatch(of: /[0-9a-f]{64}\.spark\.(?:vtt|srt|txt)/) != nil
    }

    static func reference(_ text: String) -> String? {
        guard let field = MarkdownIdentity(text).transcriptLine,
              let colon = field.firstIndex(of: ":"),
              let path = try? JSONDecoder().decode(String.self, from: Data(field[field.index(after: colon)...].utf8)),
              path.wholeMatch(of: /attachments\/[0-9a-f]{64}\.spark\.(?:vtt|srt|txt)/) != nil else { return nil }
        return path
    }

    static func read(_ article: Article, in library: LocalLibrary) async -> String? {
        guard article.kind == "播客" else { return nil }
        for doc in article.documents {
            guard let source = article.originals[doc.path], let link = reference(source),
                  let path = LibraryAsset.resolve(link, from: doc.path),
                  let asset = library.asset(path) else { continue }
            do {
                let (file, size) = try asset.openVerified(limit: 8 * 1024 * 1024)
                defer { try? file.close() }
                var info = stat()
                guard fstat(file.fileDescriptor, &info) == 0, info.st_nlink == 1,
                      let bytes = try file.read(upToCount: Int(size) + 1), bytes.count == size,
                      OfflineCapture.Asset(data: bytes, ext: (path as NSString).pathExtension, episodeTranscript: true).name == (path as NSString).lastPathComponent
                else { return nil }
                return String(validating: bytes, as: UTF8.self)
            } catch { return nil }
        }
        return nil
    }
}
