import CoreImage
import Foundation
import ImageIO

/// Advertisements among the pictures of a text that is being collected. Only signs that a picture of the
/// article does not have count, so that some advertisements stay rather than a picture of the article going.
/// The person can still take out what stayed.
public enum AdPictures {
    private static let networks = ["doubleclick.net", "googlesyndication.com", "googleadservices.com", "adnxs.com", "adsrvr.org",
                                   "amazon-adsystem.com", "criteo.com", "criteo.net", "taboola.com", "outbrain.com"]
    /// Sizes that advertising is sold in. Sizes that photos and avatars often have are not among them.
    private static let banners: Set<[Int]> = [[300, 250], [336, 280], [728, 90], [970, 90], [970, 250], [320, 50], [320, 100], [160, 600], [300, 600], [468, 60]]
    /// What a code of WeChat says that only asks to follow an account or to add a person.
    private static let follows = ["http://weixin.qq.com/r/", "https://u.wechat.com/"]

    /// The places of the pictures that are advertisements, as the text names them.
    public static func places(in text: String, of page: URL?, data: (String) -> Data?) -> Set<String> {
        let references = PictureRemoval.references(in: text)
        guard !references.isEmpty else { return [] }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        var found = Set<String>()
        for reference in references {
            let address = PictureRemoval.plain(reference.target)
            let whole = text[reference.range]
            // The address of the link around the picture.
            let link = whole.hasPrefix("[") ? whole.range(of: ")](", options: .backwards).map { String(whole[$0.upperBound...].dropLast()) } : nil
            if [address, link ?? ""].contains(where: isNetwork) {
                found.insert(reference.target)
                continue
            }
            guard let bytes = data(reference.target) else { continue }
            if let size = size(of: bytes), banners.contains([size.width, size.height]),
               leadsAway(link.map { "](" + $0 + ")" }, from: page) || offersBelow(lines, after: reference.line, page: page) {
                found.insert(reference.target)
            } else if page?.host()?.lowercased() == "mp.weixin.qq.com", reference.line * 10 >= lines.count * 9, asksToFollow(bytes) {
                found.insert(reference.target)
            }
        }
        return found
    }

    private static func isNetwork(_ address: String) -> Bool {
        guard let host = URL(string: address.trimmingCharacters(in: CharacterSet(charactersIn: "<>")))?.host()?.lowercased() else { return false }
        return networks.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    private static func site(_ url: URL?) -> String? { url?.host().map { $0.lowercased().split(separator: ".").suffix(2).joined(separator: ".") } }

    /// A link to another site that counts where its visitors came from, as paid places do.
    private static func leadsAway(_ text: String?, from page: URL?) -> Bool {
        guard let text, let home = site(page) else { return false }
        return text.matches(of: /\]\(<?(https?:\/\/[^)\s>]+)/).contains {
            let address = String($0.1)
            return address.contains(/[?&]utm_(?:campaign|medium)=/) && site(URL(string: address)) != home
        }
    }

    /// The few lines below a banner that belong to it: a title, a sentence and a button.
    private static func offersBelow(_ lines: [Substring], after line: Int, page: URL?) -> Bool {
        let below = lines.dropFirst(line + 1).filter { !$0.allSatisfy(\.isWhitespace) }.prefix(4)
        return leadsAway(below.joined(separator: "\n"), from: page)
    }

    static func size(of data: Data) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let facts = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = facts[kCGImagePropertyPixelWidth] as? Int, let height = facts[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (width, height)
    }

    /// True when the picture is mostly there for a code that follows an account.
    private static func asksToFollow(_ data: Data) -> Bool {
        guard let image = CIImage(data: data), image.extent.width * image.extent.height <= 20_000_000,
              let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]) else { return false }
        let all = image.extent.width * image.extent.height
        return detector.features(in: image).contains { feature in
            guard let code = feature as? CIQRCodeFeature, let words = code.messageString else { return false }
            return code.bounds.width * code.bounds.height * 20 >= all && follows.contains { words.hasPrefix($0) }
        }
    }
}
