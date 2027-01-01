import CryptoKit
import Foundation
import SparkCore

/// Deterministic, zero-model provenance & quantitative fingerprint extracted at ingest time.
struct BrainDocumentProvenance: Codable, Sendable, Equatable {
    let docID: String
    let revision: String
    let workKey: String
    let originKey: String?
    let doi: String?
    let arxivID: String?
    let videoOrEpisodeID: String?
    let canonicalURL: String?
    let citedExternalIdentifiers: [String]
    let speakerOrAuthor: String?
    let publishedYear: Int?
    let quantitativeMentions: [String]

    static func extract(from article: Article) -> Self {
        let joined = article.sections.joined(separator: "\n")
        let rev = ResearchArchive.fingerprint("revision", article.sections)
        let workKey = ResearchIndex.work(article)
        let directURL = ResearchOrigin.address(article)
        let canonicalURL = directURL?.absoluteString

        var doi: String?
        var arxivID: String?
        var videoOrEpisodeID: String?
        var cited = Set<String>()

        if let url = directURL, let host = url.host()?.lowercased() {
            if let code = EpisodeIndex.video(url.absoluteString) {
                videoOrEpisodeID = "video:" + code
            } else if host == "podcasts.apple.com",
                      let ep = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "i" })?.value,
                      !ep.isEmpty && ep.allSatisfy(\.isNumber) {
                videoOrEpisodeID = "apple:" + ep
            } else if ["doi.org", "dx.doi.org"].contains(host),
                      url.path.range(of: #"^/10\.\d{4,9}/.+"#, options: .regularExpression) != nil {
                doi = "doi:" + url.path.dropFirst().lowercased()
            } else if ["arxiv.org", "www.arxiv.org"].contains(host),
                      let m = url.path.wholeMatch(of: /\/(?:abs|pdf|html)\/([0-9]{4}\.[0-9]{4,5})(?:v[0-9]+)?(?:\.pdf)?/) {
                arxivID = "arxiv:" + String(m.1)
            }
        }

        // Scan body links and inline identifiers so secondary media reposts link to the same primary origin.
        for m in joined.matches(of: /10\.[0-9]{4,9}\/[^\s\)\]\>,;，。；：、”’」】（）]+/) {
            let norm = "doi:" + String(m.0).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".\"'):"))
            if doi == nil { cited.insert(norm) }
            else if norm != doi { cited.insert(norm) }
        }
        for m in joined.matches(of: /(?i)(?:arxiv\.org\/(?:abs|pdf|html)\/|arXiv:\s*)([0-9]{4}\.[0-9]{4,5})/) {
            let norm = "arxiv:" + String(m.1)
            if norm != arxivID { cited.insert(norm) }
        }
        for m in joined.matches(of: /(?:youtube\.com\/watch\?v=|youtu\.be\/)([A-Za-z0-9_-]{11})/) {
            let norm = "video:" + String(m.1)
            if norm != videoOrEpisodeID { cited.insert(norm) }
        }

        // Prefer the document's own identifier; otherwise adopt a unique cited primary identifier.
        let own = doi ?? arxivID ?? videoOrEpisodeID
        let originKey: String?
        if let own {
            originKey = stamp(own)
        } else if cited.count == 1, let only = cited.first {
            originKey = stamp(only)
        } else {
            originKey = ResearchOrigin.source(article)
        }

        // Extract normalized quantitative mentions (number + unit) for fast correction/conflict triage.
        var quant = Set<String>()
        for m in joined.matches(of: /([0-9]+(?:\.[0-9]+)?)\s*(%|％|倍|[xX](?![A-Za-z])|ms|毫秒|秒|分钟|小时|天|GW|MW|GB|MB|tokens?|次)/) {
            let num = String(m.1)
            let unit = String(m.2).lowercased()
                .replacingOccurrences(of: "％", with: "%")
                .replacingOccurrences(of: "tokens", with: "token")
            quant.insert(num + unit)
        }

        let year = (article.title + " " + String(joined.prefix(400)))
            .matches(of: /\b(20[0-3][0-9])\b/)
            .compactMap { Int($0.1) }
            .first
        let speaker = article.meta.speaker.trimmingCharacters(in: .whitespacesAndNewlines)

        return BrainDocumentProvenance(
            docID: article.id,
            revision: rev,
            workKey: workKey,
            originKey: originKey,
            doi: doi,
            arxivID: arxivID,
            videoOrEpisodeID: videoOrEpisodeID,
            canonicalURL: canonicalURL,
            citedExternalIdentifiers: cited.sorted(),
            speakerOrAuthor: speaker.isEmpty ? nil : speaker,
            publishedYear: year,
            quantitativeMentions: quant.sorted()
        )
    }

    private static func stamp(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
