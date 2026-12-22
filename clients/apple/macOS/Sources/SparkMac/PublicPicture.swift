import Foundation
import ImageIO
import Observation
import SwiftUI

/// A picture as other readers receive it. The service has already removed its metadata.
struct PublicPicture: @unchecked Sendable {
    let image: CGImage
    /// Only the first frame is shown, but all of them are public.
    let frames: Int

    init?(type: String, data: Data) {
        guard ["image/jpeg", "image/png", "image/webp"].contains(type),
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 1600,
              ] as CFDictionary) else { return nil }
        self.image = image
        frames = CGImageSourceGetCount(source)
    }
}

extension ServiceConnection {
    /// The processed picture of the member's own document, before publishing.
    func draftPicture(_ source: PublicationSource, name: String) async throws -> PublicPicture {
        try await picture(["document": source.id, "rev": source.rev, "name": name])
    }

    func publishedPicture(id: String, position: Int) async throws -> PublicPicture {
        try await picture(["id": id, "position": position])
    }

    private func picture(_ payload: [String: Any]) async throws -> PublicPicture {
        struct Reply: Decodable { let type, data: String }
        let reply: Reply = try await call("publication_picture", payload)
        guard let data = Data(base64Encoded: reply.data), let picture = PublicPicture(type: reply.type, data: data) else {
            throw Failure(code: 415, reason: "unsupported_picture")
        }
        return picture
    }
}

/// Pictures opened in the square or in the member's own history. Nothing loads until asked.
@MainActor @Observable
final class PublicPictureShelf {
    enum State { case loading, ready([PublicPicture]), failed }

    private(set) var states: [String: State] = [:]
    private var tasks: [String: Task<Void, Never>] = [:]
    private var generation = UUID()

    func reset() {
        generation = UUID()
        tasks.values.forEach { $0.cancel() }
        tasks = [:]
        states = [:]
    }

    func load(_ record: PublicationRecord, on link: ServiceLink) {
        guard link.info.canPublish, (1...100).contains(record.pictures), tasks[record.id] == nil else { return }
        if case .ready = states[record.id] { return }
        let stamp = generation
        states[record.id] = .loading
        tasks[record.id] = Task {
            var pictures: [PublicPicture] = []
            var failed = false
            do {
                for position in 0..<record.pictures {
                    pictures.append(try await link.api.publishedPicture(id: record.id, position: position))
                    guard stamp == generation else { return }
                }
            } catch { failed = true }
            guard stamp == generation else { return }
            states[record.id] = failed ? .failed : .ready(pictures)
            tasks[record.id] = nil
        }
    }
}

struct PublicPictureView: View {
    let picture: PublicPicture
    let label: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(decorative: picture.image, scale: 1).resizable().scaledToFit()
                .frame(maxWidth: 420, maxHeight: 220, alignment: .leading)
                .accessibilityHidden(false).accessibilityLabel(Text(verbatim: label))
            if picture.frames > 1 {
                Text("动图，共 \(picture.frames) 帧，这里只显示第一帧。").font(.callout).foregroundStyle(Theme.muted)
            }
        }
    }
}
