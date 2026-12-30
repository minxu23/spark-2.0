import CryptoKit
import Foundation

/// Stable metadata can establish a common carrier. Distinct URLs alone cannot
/// establish independent evidence, and a shared title cannot merge two works.
enum ResearchOrigin {
  static func address(_ a: Article) -> URL? {
    let header = a.sections.prefix(5).flatMap { $0.split(separator:"\n") }
    let link = header.first { line in
      ["- 视频链接：", "- 链接：", "- 原始链接："].contains { line.hasPrefix($0) }
    }.flatMap { line -> String? in
      let part = line.split(separator:"：", maxSplits:1).last?.trimmingCharacters(in:.whitespaces)
      return part.flatMap { $0.hasPrefix("https://") && !$0.contains(" ") ? $0 : nil }
    }
    guard let address = a.meta.episodeURL?.absoluteString ?? link,
          let canonical = EpisodeIndex.address(address),
          let url = URL(string:canonical), url.user == nil, url.password == nil,
          url.host() != nil, url.path.count > 1 else { return nil }
    return url
  }

  static func source(_ a: Article) -> String? {
    guard let url = address(a), let host = url.host() else { return nil }
    let canonical = url.absoluteString
    let key: String
    if let code = EpisodeIndex.video(canonical) {
      key = "video/" + code
    } else if host == "podcasts.apple.com",
              let episode = URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems?
                .first(where:{ $0.name == "i" })?.value,
              !episode.isEmpty && episode.allSatisfy(\.isNumber) {
      key = "apple/" + episode
    } else if ["doi.org", "dx.doi.org"].contains(host),
              url.path.range(of: #"^/10\.\d{4,9}/.+"#, options:.regularExpression) != nil {
      key = "doi/" + url.path.lowercased()
    } else if ["arxiv.org","www.arxiv.org"].contains(host),
              let match = url.path.wholeMatch(of: /\/(?:abs|pdf|html)\/([0-9]{4}\.[0-9]{4,5})(?:v[0-9]+)?(?:\.pdf)?/) {
      key = "arxiv/" + match.1
    } else {
      guard !["youtube.com","www.youtube.com","youtu.be"].contains(host) else { return nil }
      key = "source/" + canonical
    }
    return SHA256.hash(data:Data(key.utf8)).map { String(format:"%02x",$0) }.joined()
  }

  /// A verified observation is counted once per claim. Its wrappers can be
  /// numerous. An independent replication needs its own verified origin.
  struct Observation: Hashable {
    let claim: String
    let origin: String
  }
  struct Attribution {
    let document: String
    let claim: String
    /// The original event, interview, paper or independently made observation.
    /// Supplied by provenance review, never guessed from a URL or a co-mention.
    let verifiedOrigin: String?
  }
  static func observations(_ links: [Attribution]) -> [Observation: Set<String>] {
    var groups = [Observation: Set<String>]()
    for link in links {
      guard let origin = link.verifiedOrigin, !origin.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            !link.claim.isEmpty, !link.document.isEmpty else { continue }
      groups[Observation(claim: link.claim, origin: origin), default: []].insert(link.document)
    }
    return groups
  }
}
