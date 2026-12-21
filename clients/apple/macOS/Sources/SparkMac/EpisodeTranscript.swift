import Foundation

/// Only the format and bytes cross the service boundary. The Mac chooses the full relative path.
struct EpisodeTranscript: Sendable {
    let asset: OfflineCapture.Asset
    let link: String
    let digest: String

    init(_ asset: OfflineCapture.Asset) throws {
        guard ["vtt","srt","txt"].contains(asset.ext),
              asset.data.count <= LocalLibrary.perFile, !asset.data.contains(0),
              let text = String(validating:asset.data,as:UTF8.self),
              text.contains(where:{ !$0.isWhitespace && $0 != "\u{FEFF}" }) else {
            throw LibraryWriter.Failure("原始字幕为空、超过大小限制或包含无效字符。")
        }
        let name = asset.name
        let path = "attachments/" + name
        guard TranscriptEvidence.permitted(path) else { throw LibraryIssue.protected }
        self.asset = asset
        link = path
        digest = String(name.prefix(64))
    }

    init(text: String) throws {
        try self.init(.init(data:Data(text.utf8),ext:"txt",episodeTranscript:true))
    }

    func store(beside document: String, in library: LocalLibrary) throws {
        try Task.checkCancellation()
        let parent = (document as NSString).deletingLastPathComponent
        let folder = parent.isEmpty ? "attachments" : parent + "/attachments"
        try OfflineCapture.store(asset,at:folder + "/attachment.md",library:library)
        try Task.checkCancellation()
    }
}
