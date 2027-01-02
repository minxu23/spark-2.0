import Foundation

/// What a YouTube video is called and whose channel it is on, so that one collected
/// episode is not kept under a placeholder and the site's address.
public struct VideoName: Sendable, Equatable {
    public let title, channel: String

    /// Nil when YouTube does not answer. The episode is then collected with the placeholder.
    public static func read(_ video: String, load: @Sendable (URLRequest) async throws -> (Data, URLResponse) = { try await URLSession.shared.data(for: $0) }) async -> VideoName? {
        var address = URLComponents(string: "https://www.youtube.com/oembed")!
        address.queryItems = [.init(name: "format", value: "json"), .init(name: "url", value: "https://www.youtube.com/watch?v=" + video)]
        var request = URLRequest(url: address.url!)
        request.timeoutInterval = 8
        guard let (data, response) = try? await load(request), (response as? HTTPURLResponse)?.statusCode ?? 200 == 200,
              let answer = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        func line(_ key: String) -> String {
            String((answer[key] as? String ?? "").components(separatedBy: .newlines).joined(separator: " ")
                .trimmingCharacters(in: .whitespaces).prefix(200))
        }
        let name = VideoName(title: line("title"), channel: line("author_name"))
        return name.title.isEmpty && name.channel.isEmpty ? nil : name
    }
}
