import AppKit
import Testing
@testable import SparkMac

struct PodcastCoverTests {
    private func contrast(_ rgb: UInt32) -> Double {
        let channels = [16, 8, 0].map { Double(rgb >> $0 & 255) / 255 }
        let linear = channels.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
        return 1.05 / (0.05 + linear[0] * 0.2126 + linear[1] * 0.7152 + linear[2] * 0.0722)
    }

    @MainActor @Test func selectedColorsMatchAliases() {
        let catalog = ShelfCatalog()
        let colors: [String: UInt32] = [
            "硅谷101": 0xCC4500, "SemiAnalysis Weekly": 0x0B294B,
            "Huberman Lab": 0x0078D4, "Huberman Lab Podcast": 0x0078D4,
            "The Diary Of A CEO": 0x1F1F1F
        ]
        for (name, expected) in colors {
            let index = ShowArt.artworkIndex(name, catalog: catalog)
            #expect(PodcastCoverColor.approved(index) == expected)
            #expect(contrast(expected) >= 4.5)
        }
        #expect(PodcastCoverColor.approved(ShowArt.artworkIndex("其他节目", catalog: catalog)) == nil)
    }

    @Test func whiteTitlesRemainLegible() {
        for r in stride(from: UInt32(0), through: 255, by: 17) {
            for g in stride(from: UInt32(0), through: 255, by: 17) {
                for b in stride(from: UInt32(0), through: 255, by: 17) {
                    let color = PodcastCoverColor.adjusted(r << 16 | g << 8 | b)
                    #expect(contrast(color) >= 4.5)
                }
            }
        }
        #expect(PodcastCoverColor.adjusted(0) == 0x1F1F1F)
        #expect(PodcastCoverColor.adjusted(0x0B294B) == 0x0B294B)
        #expect(PodcastCoverColor.fallback("A Show") == PodcastCoverColor.fallback("ashow"))
        for i in 0..<100 {
            #expect(contrast(PodcastCoverColor.fallback("节目 \(i)")) >= 4.5)
        }
    }

    @Test func localArtworkSampling() throws {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: 40, height: 40, bitsPerComponent: 8,
                                            bytesPerRow: 160, space: space,
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        func sample() throws -> UInt32? {
            let image = try #require(context.makeImage())
            let png = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
            return PodcastCoverColor.sample(png)
        }
        #expect(try sample() == nil)
        #expect(PodcastCoverColor.sample(Data("bad image".utf8)) == nil)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        context.setFillColor(red: 0, green: 0.4, blue: 0.2, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 40))
        #expect(try sample() == 0x006633)
        context.setFillColor(red: 0.6, green: 0.2, blue: 0, alpha: 1)
        context.fill(CGRect(x: 8, y: 0, width: 30, height: 40))
        #expect(try sample() == 0x993300)
    }
}
