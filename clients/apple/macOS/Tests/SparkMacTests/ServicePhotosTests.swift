import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import SparkMac

struct ServicePhotosTests {
    @Test func heicBecomesAnUprightJPEGWithoutPrivateData() throws {
        let root = try WorkflowTests().root()
        let photo = try picture("IMG_1.HEIC", .heic, 300, 200, orientation: 6, in: root)
        let original = try Data(contentsOf: photo)
        let taken = try picture("img_1.jpg", .jpeg, 40, 40, in: root)
        let result = try ServicePhotos.prepare([photo, taken])
        #expect(result.converted == 1)
        #expect(result.attachments.items.map(\.name) == ["IMG_1-2.jpg", "img_1.jpg"])
        #expect(result.attachments.items[1].bytes == (try Data(contentsOf: taken)))
        let bytes = result.attachments.items[0].bytes
        let info = try properties(bytes)
        #expect(bytes.starts(with: [0xff, 0xd8, 0xff]))
        #expect(info[kCGImagePropertyPixelWidth] as? Int == 200 && info[kCGImagePropertyPixelHeight] as? Int == 300)
        #expect(info[kCGImagePropertyGPSDictionary] == nil)
        #expect(bytes.range(of: Data("PrivateCamera".utf8)) == nil)
        #expect(original.range(of: Data("PrivateCamera".utf8)) != nil)
        #expect(try Data(contentsOf: photo) == original)
    }

    @Test func oversizedPhotosShareTheLimitAndSmallOnesKeepTheirBytes() throws {
        let root = try WorkflowTests().root()
        let large = try ["a.jpg", "b.jpg"].map { try picture($0, .jpeg, 2000, 1500, noise: true, in: root) }
        let small = try picture("c.jpg", .jpeg, 60, 40, in: root)
        #expect(throws: ServiceAttachments.Rejection.capacity) { try ServiceAttachments(selected: large) }
        let result = try ServicePhotos.prepare(large + [small])
        #expect(result.converted == 2)
        #expect(result.attachments.items.map(\.name) == ["a.jpg", "b.jpg", "c.jpg"])
        #expect(result.attachments.byteCount <= ServiceAttachments.maximumBytes)
        #expect(result.attachments.items[2].bytes == (try Data(contentsOf: small)))
        let untouched = try ServicePhotos.prepare([small])
        #expect(untouched.converted == 0)
        #expect(untouched.attachments.fingerprint == (try ServiceAttachments(selected: [small]).fingerprint))
    }

    @Test func unreadablePhotoAndLargeOtherFilesAreRefused() throws {
        let root = try WorkflowTests().root()
        let damaged = root.appendingPathComponent("bad.heic")
        try Data("not a photo".utf8).write(to: damaged)
        #expect(throws: ServiceAttachments.Rejection.photo) { try ServicePhotos.prepare([damaged]) }
        let large = root.appendingPathComponent("large.pdf")
        try Data(repeating: 1, count: ServiceAttachments.maximumBytes + 1).write(to: large)
        #expect(throws: ServiceAttachments.Rejection.capacity) { try ServicePhotos.prepare([large]) }
    }

    static func location(_ bytes: Data) -> Any? {
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let values = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }
        return values[kCGImagePropertyGPSDictionary]
    }

    private func properties(_ bytes: Data) throws -> [CFString: Any] {
        let source = try #require(CGImageSourceCreateWithData(bytes as CFData, nil))
        return try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    }

    func picture(_ name: String, _ type: UTType, _ width: Int, _ height: Int, orientation: Int = 1,
                         noise: Bool = false, in root: URL) throws -> URL {
        var pixels = [UInt8](repeating: 120, count: width * height * 4)
        if noise { arc4random_buf(&pixels, pixels.count) }
        let provider = try #require(CGDataProvider(data: Data(pixels) as CFData))
        let image = try #require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider,
            decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let url = root.appendingPathComponent(name)
        let target = try #require(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(target, image, [
            kCGImagePropertyOrientation: orientation,
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "PrivateCamera"],
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 1.5, kCGImagePropertyGPSLatitudeRef: "N"],
        ] as [CFString: Any] as CFDictionary)
        #expect(CGImageDestinationFinalize(target))
        return url
    }
}
