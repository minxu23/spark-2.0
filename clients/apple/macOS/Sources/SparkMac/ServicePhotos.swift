import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Photos chosen for a service copy. HEIC cannot be published and camera files exceed the
/// attachment limit, so a JPEG copy is sent. The file on disk is only read.
struct ServicePhotos: Sendable {
    static let sourceLimit = 64 * 1024 * 1024
    private static let sides = [4096, 3200, 2560, 2048, 1600, 1200, 900, 640]

    let attachments: ServiceAttachments
    /// Selected files that are sent as a new JPEG instead of their own bytes.
    let converted: Int
    /// The attachment names in the order of the files.
    var names: [String] = []

    static func isHEIC(_ url: URL) -> Bool { ["heic", "heif"].contains(url.pathExtension.lowercased()) }
    private static func isJPEG(_ url: URL) -> Bool { ["jpg", "jpeg"].contains(url.pathExtension.lowercased()) }

    /// Other still pictures become a JPEG only when their own bytes do not fit.
    private static func isPicture(_ url: URL) -> Bool {
        ["png", "webp", "avif", "bmp"].contains(url.pathExtension.lowercased())
    }

    struct Source: Sendable {
        let url: URL
        let name: String
        /// A picture that the app picked by itself must not carry the place where it was taken.
        var dropsLocation = false
    }

    static func prepare(_ urls: [URL]) throws -> ServicePhotos {
        try prepare(urls.map { Source(url: $0, name: $0.lastPathComponent) })
    }

    static func prepare(_ files: [Source], limit: Int = ServiceAttachments.maximumBytes) throws -> ServicePhotos {
        guard files.count <= ServiceAttachments.maximumCount else { throw ServiceAttachments.Rejection.capacity }
        var kept = [(name: String, bytes: Data)]()
        var photos = [(file: Source, bytes: Data, redraw: Bool)]()
        var remaining = limit
        for file in files where !isHEIC(file.url) && !isJPEG(file.url) && !isPicture(file.url) {
            let bytes = try ServiceAttachments.readSelection(file.url, limit: remaining)
            kept.append((file.name, bytes))
            remaining -= bytes.count
        }
        for file in files where isHEIC(file.url) || isJPEG(file.url) || isPicture(file.url) {
            try Task.checkCancellation()
            let bytes = try ServiceAttachments.readSelection(file.url, limit: sourceLimit)
            photos.append((file, bytes, isHEIC(file.url) || file.dropsLocation && hasLocation(bytes)))
        }
        // Files that already fit keep their own bytes.
        if !photos.contains(where: \.redraw), photos.reduce(0, { $0 + $1.bytes.count }) <= remaining {
            return .init(attachments: try .init(prepared: kept + photos.map { ($0.file.name, $0.bytes) }), converted: 0,
                         names: files.map(\.name))
        }
        let given = Set(files.filter { !isHEIC($0.url) }.map { $0.name.lowercased() })
        // Many photos can never fit at full size, so the largest sizes are not tried.
        for side in sides where photos.count <= 12 || side <= 2048 {
            var taken = given
            var room = remaining
            var result = [(name: String, bytes: Data)]()
            var converted = 0
            for (index, photo) in photos.enumerated() {
                try Task.checkCancellation()
                // Leave an equal share for each photo still to come.
                let share = room / (photos.count - index)
                let own = !photo.redraw && photo.bytes.count <= share
                let bytes = own ? photo.bytes : try jpeg(photo.bytes, side: side)
                guard bytes.count <= share else { break }
                var name = photo.file.name
                if !own {
                    converted += 1
                    if !isJPEG(photo.file.url) {
                        name = unused((name as NSString).deletingPathExtension, "jpg", taken: &taken)
                    }
                }
                room -= bytes.count
                result.append((name, bytes))
            }
            guard result.count == photos.count else { continue }
            let sent = Dictionary(zip(photos.map(\.file.url), result.map(\.name)), uniquingKeysWith: { first, _ in first })
            return .init(attachments: try .init(prepared: kept + result), converted: converted,
                         names: files.map { sent[$0.url] ?? $0.name })
        }
        throw ServiceAttachments.Rejection.capacity
    }

    static func unused(_ stem: String, _ suffix: String, taken: inout Set<String>) -> String {
        let end = suffix.isEmpty ? "" : "." + suffix
        var name = stem + end
        var number = 2
        while !taken.insert(name.lowercased()).inserted {
            name = "\(stem)-\(number)" + end
            number += 1
        }
        return name
    }

    private static func hasLocation(_ bytes: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let values = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return false }
        return values[kCGImagePropertyGPSDictionary] != nil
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
            CGImageDestinationAddImage(target, try opaque(image), [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
            guard CGImageDestinationFinalize(target) else { throw ServiceAttachments.Rejection.photo }
            return output as Data
        }
    }

    /// JPEG has no transparency. Clear areas become white instead of black.
    private static func opaque(_ image: CGImage) throws -> CGImage {
        guard ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo) else { return image }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let page = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                   space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw ServiceAttachments.Rejection.photo
        }
        let area = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        page.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        page.fill(area)
        page.draw(image, in: area)
        guard let result = page.makeImage() else { throw ServiceAttachments.Rejection.photo }
        return result
    }

    /// A small preview. Nil means that the file cannot be read as a picture.
    static func thumbnail(_ url: URL) -> CGImage? {
        autoreleasepool {
            guard let bytes = try? ServiceAttachments.readSelection(url, limit: sourceLimit),
                  let source = CGImageSourceCreateWithData(bytes as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else {
                return nil
            }
            return CGImageSourceCreateThumbnailAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 900,
            ] as CFDictionary)
        }
    }
}
