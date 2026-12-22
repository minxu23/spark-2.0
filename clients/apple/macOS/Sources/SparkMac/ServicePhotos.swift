import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Photos chosen for a service copy. HEIC cannot be published and camera files exceed the
/// attachment limit, so a JPEG copy is sent. The file on disk is only read.
struct ServicePhotos: Sendable {
    static let sourceLimit = 64 * 1024 * 1024
    private static let sides = [4096, 3200, 2560, 2048, 1600, 1200]

    let attachments: ServiceAttachments
    /// Selected files that are sent as a new JPEG instead of their own bytes.
    let converted: Int

    static func isHEIC(_ url: URL) -> Bool { ["heic", "heif"].contains(url.pathExtension.lowercased()) }
    private static func isJPEG(_ url: URL) -> Bool { ["jpg", "jpeg"].contains(url.pathExtension.lowercased()) }

    static func prepare(_ urls: [URL]) throws -> ServicePhotos {
        guard urls.count <= ServiceAttachments.maximumCount else { throw ServiceAttachments.Rejection.capacity }
        let limit = ServiceAttachments.maximumBytes
        var kept = [(url: URL, bytes: Data)]()
        var photos = [(url: URL, bytes: Data)]()
        var remaining = limit
        for url in urls where !isHEIC(url) && !isJPEG(url) {
            let bytes = try ServiceAttachments.readSelection(url, limit: remaining)
            kept.append((url, bytes))
            remaining -= bytes.count
        }
        for url in urls where isHEIC(url) || isJPEG(url) {
            try Task.checkCancellation()
            photos.append((url, try ServiceAttachments.readSelection(url, limit: sourceLimit)))
        }
        // JPEG files that already fit keep their own bytes.
        let small = photos.filter { isJPEG($0.url) }
        let fits = small.count == photos.count && small.reduce(0) { $0 + $1.bytes.count } <= remaining
        if photos.isEmpty || fits {
            return .init(attachments: try .init(prepared: (kept + photos).map { ($0.url.lastPathComponent, $0.bytes) }),
                         converted: 0)
        }
        var taken = Set(urls.filter { !isHEIC($0) }.map { $0.lastPathComponent.lowercased() })
        let names = photos.map { photo -> String in
            guard isHEIC(photo.url) else { return photo.url.lastPathComponent }
            let stem = photo.url.deletingPathExtension().lastPathComponent
            var name = stem + ".jpg"
            var number = 2
            while !taken.insert(name.lowercased()).inserted {
                name = "\(stem)-\(number).jpg"
                number += 1
            }
            return name
        }
        for side in sides {
            var room = remaining
            var result = [(String, Data)]()
            var converted = 0
            for (index, photo) in photos.enumerated() {
                try Task.checkCancellation()
                // Leave an equal share for each photo still to come.
                let share = room / (photos.count - index)
                let own = isJPEG(photo.url) && photo.bytes.count <= share
                let bytes = own ? photo.bytes : try jpeg(photo.bytes, side: side)
                guard bytes.count <= share else { break }
                if !own { converted += 1 }
                room -= bytes.count
                result.append((names[index], bytes))
            }
            guard result.count == photos.count else { continue }
            return .init(attachments: try .init(prepared: kept.map { ($0.url.lastPathComponent, $0.bytes) } + result),
                         converted: converted)
        }
        throw ServiceAttachments.Rejection.capacity
    }

    /// Draws the picture upright. No location, camera or date is carried over.
    private static func jpeg(_ bytes: Data, side: Int) throws -> Data {
        try autoreleasepool {
            guard let source = CGImageSourceCreateWithData(bytes as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), [
                      kCGImageSourceCreateThumbnailFromImageAlways: true,
                      kCGImageSourceCreateThumbnailWithTransform: true,
                      kCGImageSourceThumbnailMaxPixelSize: side,
                  ] as CFDictionary) else { throw ServiceAttachments.Rejection.photo }
            let output = NSMutableData()
            guard let target = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else {
                throw ServiceAttachments.Rejection.photo
            }
            CGImageDestinationAddImage(target, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
            guard CGImageDestinationFinalize(target) else { throw ServiceAttachments.Rejection.photo }
            return output as Data
        }
    }
}
