import SparkCapture
import SparkMobile
import WebKit

/// The shared page reader with the errors of this app.
@MainActor final class WebCapture {
    typealias Page = SparkCapture.WebCapture.Page

    static func configuration() async throws -> WKWebViewConfiguration { try await SparkCapture.WebCapture.configuration() }

    static func allows(_ url: URL, from origin: URL) -> Bool { SparkCapture.WebCapture.allows(url, from: origin) }

    /// A page that the person asked for. A post on X cannot be opened without an account, so it is read another way,
    /// which a subscription must not use for a whole list of posts.
    func read(_ url: URL, load: @escaping Subscriptions.Load = Subscriptions.network) async throws -> Page {
        if let post = try await SitePages.post(url, load: load) { return post }
        return try await capture(url, requiresBody: true)
    }

    func capture(_ url: URL, requiresBody: Bool = false, fixture: String? = nil) async throws -> Page {
        do {
            return try await SparkCapture.WebCapture().capture(url, requiresBody: requiresBody, fixture: fixture)
        } catch let failure as CaptureFailure {
            throw LibraryWriter.Failure(failure.localizedDescription)
        }
    }
}
