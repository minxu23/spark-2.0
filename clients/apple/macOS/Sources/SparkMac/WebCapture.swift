import SparkCapture
import WebKit

/// The shared page reader with the errors of this app.
@MainActor final class WebCapture {
    typealias Page = SparkCapture.WebCapture.Page

    static func configuration() async throws -> WKWebViewConfiguration { try await SparkCapture.WebCapture.configuration() }

    static func allows(_ url: URL, from origin: URL) -> Bool { SparkCapture.WebCapture.allows(url, from: origin) }

    func capture(_ url: URL, requiresBody: Bool = false, fixture: String? = nil) async throws -> Page {
        do {
            return try await SparkCapture.WebCapture().capture(url, requiresBody: requiresBody, fixture: fixture)
        } catch let failure as CaptureFailure {
            throw LibraryWriter.Failure(failure.localizedDescription)
        }
    }
}
