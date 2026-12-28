import Foundation
import ImageIO

enum PodcastCoverColor {
    // Reviewed Apple Podcasts samples, adjusted for white titles. Keep these stable
    // even when an individual episode supplies a different promotional image.
    static func approved(_ index: Int) -> UInt32? {
        switch index {
        case 1: 0xCC4500
        case 6: 0x0B294B
        case 7: 0x0078D4
        case 8: 0x1F1F1F
        default: nil
        }
    }

    static func fallback(_ name: String) -> UInt32 {
        switch name {
        case "声东击西": return 0x224967
        case "知行小酒馆": return 0x27564D
        case "科技早知道": return 0x554D79
        case "忽左忽右": return adjusted(0xE1B865)
        case "无人知晓": return 0x323437
        default: break
        }
        let choices: [UInt32] = [0x224967, 0x27564D, 0x554D79, 0x96590C, 0x323437, 0xA75432,
                                 0x844560, 0x1D6471, 0x2F4A70, 0x465E93, 0x2C655E, 0x9E504B]
        // Unlike hashValue or the catalog position, this is stable across launches.
        let key = name.lowercased().filter { !$0.isWhitespace }.utf8.reduce(UInt32(0)) { $0 &* 31 &+ UInt32($1) }
        return choices[Int(key) % choices.count]
    }

    #if os(macOS)
    static func sample(_ asset: LibraryAsset) async -> UInt32? {
        guard !Task.isCancelled, let data = try? await asset.read(), !Task.isCancelled else { return nil }
        return sample(data)
    }

    #endif

    static func sample(_ data: Data) -> UInt32? {
        dominantRGB(data).map(adjusted)
    }

    static func dominantRGB(_ data: Data) -> UInt32? {
        let size = 40
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: size
              ] as CFDictionary),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                                      bytesPerRow: size * 4, space: space,
                                      bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue),
              let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        context.draw(thumbnail, in: CGRect(x: 0, y: 0, width: size, height: size))

        // Group similar pixels, ignoring transparency. A white backdrop often
        // surrounds a much smaller brand mark, so prefer a meaningful accent there.
        var bins: [Int: (count: Int, red: Int, green: Int, blue: Int)] = [:]
        var opaque = 0
        for i in stride(from: 0, to: size * size * 4, by: 4) where bytes[i + 3] >= 224 {
            let alpha = Int(bytes[i + 3])
            let r = Int(bytes[i]) * 255 / alpha
            let g = Int(bytes[i + 1]) * 255 / alpha
            let b = Int(bytes[i + 2]) * 255 / alpha
            let key = (r >> 5) << 6 | (g >> 5) << 3 | (b >> 5)
            let bin = bins[key] ?? (0, 0, 0, 0)
            bins[key] = (bin.count + 1, bin.red + r, bin.green + g, bin.blue + b)
            opaque += 1
        }
        let ranked = bins.sorted {
            if $0.value.count == $1.value.count { return $0.key < $1.key }
            return $0.value.count > $1.value.count
        }
        var backdrop: UInt32?
        for (_, bin) in ranked {
            guard bin.count * 100 >= opaque else { break }
            let r = bin.red / bin.count, g = bin.green / bin.count, b = bin.blue / bin.count
            let color = UInt32(r << 16 | g << 8 | b)
            if max(r, g, b) - min(r, g, b) >= 28 { return color }
            if backdrop == nil {
                backdrop = color
                if min(r, g, b) < 210 { break }
            }
        }
        return backdrop
    }

    // Keep vivid hues. Remove shared white from pale colors first, then reduce
    // luminance only as far as needed for a white title at 4.5:1 or better.
    static func adjusted(_ rgb: UInt32) -> UInt32 {
        var channels = [16, 8, 0].map { Double((rgb >> $0) & 255) / 255 }
        let floor = channels.min() ?? 0
        let spread = (channels.max() ?? 0) - floor
        if spread > 0.10 && floor > 0.35 {
            channels = channels.map { $0 - floor * 0.65 }
        }
        let linear = channels.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
        let light = linear[0] * 0.2126 + linear[1] * 0.7152 + linear[2] * 0.0722
        let scale = min(1, (1.05 / 4.55 - 0.05) / max(light, 0.001))
        return linear.reduce(UInt32(0)) { result, c in
            let v = c * scale + max(0, 0.014 - light)
            let channel = v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055
            return result << 8 | UInt32((channel * 255).rounded())
        }
    }
}
