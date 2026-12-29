import AppKit
import Testing
@testable import SparkMac

struct PodcastArtworkTests {
    private let xml = """
        <rss xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd"><channel>
        <title>Sample</title><itunes:image href="https://publisher.example/show.png"/>
        <item><title>Private episode title</title><itunes:image href="https://publisher.example/ep.png"/></item>
        </channel></rss>
        """

    @Test func sourceSelection() throws {
        var feed = Subscription(title: "Sample", kind: "播客", url: try #require(URL(string: "https://publisher.example/feed")))
        var article = Article(id: "1", kind: "播客", source: "Sample", title: "Private episode title", summary: "", sections: [])
        func find(_ sources: [Subscription]) -> PodcastArtworkSource? {
            PodcastArtworkSource.match(name: "Sample", episodes: [article], subscriptions: sources)
        }
        #expect(find([]) == nil)
        #expect(find([feed, feed]) == nil)
        let resolved = try #require(find([feed]))
        #expect(resolved.feed == feed.url)
        let query = try #require(resolved.lookupURL(country: "US")?.query)
        #expect(query.contains("term=Sample") && !query.contains("episode") && !query.contains("publisher"))
        feed.privateFeed = true
        #expect(find([feed]) == nil)
        article.meta.episodeURL = URL(string: "https://podcasts.apple.com/us/podcast/sample/id12345?i=456")
        #expect(find([feed]) == nil)
        #expect(find([])?.appleID == "12345")
        feed.privateFeed = nil
        feed.url = try #require(URL(string: "https://publisher.example/feed?token=12345"))
        #expect(find([feed]) == nil)
    }

    @Test func rejectAmbiguousMatches() {
        let source = PodcastArtworkSource(name: "Sample", feed: nil, appleID: nil, author: "")
        let one = #"{"collectionId":5,"collectionName":"Sample","artistName":"Kate","feedUrl":"https://publisher.example/feed"}"#
        let two = #"{"collectionId":9,"collectionName":"Sample","artistName":"Carl","feedUrl":"https://second.example/feed"}"#
        let response = Data("{\"results\":[\(one),\(two)]}".utf8)
        #expect(source.publisherFeed(response) == nil)
        let author = PodcastArtworkSource(name: "Sample", feed: nil, appleID: nil, author: "Kate")
        #expect(author.publisherFeed(response)?.host == "publisher.example")
        let exact = PodcastArtworkSource(name: "Sample", feed: nil, appleID: "9", author: "")
        #expect(exact.publisherFeed(response)?.host == "second.example")
        #expect(source.publisherFeed(Data(#"{"results":[{"collectionName":"Sample","feedUrl":"https://127.0.0.1/rss"}]}"#.utf8)) == nil)
    }

    @Test func publisherArtworkOnly() async throws {
        let parser = FeedParser()
        #expect(try parser.parse(Data(xml.utf8)).count == 1)
        #expect(parser.showArtwork == "https://publisher.example/show.png")
        let context = try #require(CGContext(data: nil, width: 20, height: 20, bitsPerComponent: 8, bytesPerRow: 80,
                                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
        let image = try #require(context.makeImage())
        let png = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        let source = PodcastArtworkSource(name: "Sample", feed: nil, appleID: "123", author: "")
        let result = await source.resolve { url in
            if url.host == "itunes.apple.com" {
                return Data(#"{"results":[{"collectionId":123,"feedUrl":"https://publisher.example/feed"}]}"#.utf8)
            }
            if url.path == "/feed" { return Data(xml.utf8) }
            #expect(url.absoluteString == "https://publisher.example/show.png")
            return png
        }
        #expect(result == 0x1F1F1F)
    }
}
