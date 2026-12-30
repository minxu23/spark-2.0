import Foundation

/// A public search query is deliberately separate from the private research question.
public struct ResearchReference: Codable, Equatable, Identifiable, Sendable {
    public let title: String
    public let url: URL
    public let abstract: String
    public var id: String { url.absoluteString }
    public var source: ResearchCorpus.Source { .init(title: title, paragraphs: [abstract]) }

    public static func search(_ query: String) throws -> URLRequest {
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (2...240).contains(words.count), var url = URLComponents(string: "https://api.openalex.org/works") else {
            throw ResearchFailure("请另填 2 至 240 字的公开检索词。")
        }
        url.queryItems = [URLQueryItem(name:"search", value:words), .init(name:"per_page", value:"8"),
                          .init(name:"select",value:"id,doi,title,publication_year,abstract_inverted_index")]
        guard let endpoint = url.url else { throw ResearchFailure("检索词无效。") }
        return URLRequest(url:endpoint,timeoutInterval:30)
    }

    public static func parse(_ data: Data) throws -> [Self] {
        struct Work: Decodable {
            let id: URL
            let title: String?
            let publication_year: Int?
            let abstract_inverted_index: [String:[Int]]?
        }
        struct Results: Decodable { let results: [Work] }
        guard data.count <= 4_000_000 else { throw ResearchFailure("外部检索结果过大。") }
        var seen = Set<URL>()
        return try JSONDecoder().decode(Results.self,from:data).results.prefix(8).compactMap { work in
            guard work.id.scheme == "https", work.id.host == "openalex.org", work.id.user == nil,
                  work.id.absoluteString.wholeMatch(of: /https:\/\/openalex\.org\/W[0-9]+/) != nil,
                  let title = work.title, !title.isEmpty, let index = work.abstract_inverted_index,
                  !index.isEmpty, index.count <= 4000 else { return nil }
            var words = [Int:String]()
            for (word, positions) in index {
                for position in positions {
                    guard (0..<5000).contains(position), words[position] == nil else { return nil }
                    words[position] = word
                }
            }
            let body = words.sorted { $0.key < $1.key }.map(\.value).joined(separator:" ")
            guard (50...16000).contains(body.count), seen.insert(work.id).inserted else { return nil }
            return Self(title:"论文摘要 · " + (work.publication_year.map(String.init) ?? "年份未知") + " · " +
                            String(title.prefix(220)).replacingOccurrences(of:"\n",with:" "), url:work.id, abstract:body)
        }
    }
}
