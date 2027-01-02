import SparkCapture
import SparkMobile
import WebKit

/// The shared page reader with the errors of this app.
@MainActor final class WebCapture {
    typealias Page = SparkCapture.WebCapture.Page

    struct ArchivePage {
        let page: Page
        let isPaper: Bool
        let pdf: OfflineCapture.Asset?

        init(title: String, markdown: String, url: URL, author: String = "", published: String = "",
             isPaper: Bool = false, pdf: OfflineCapture.Asset? = nil) {
            self.init(page: .init(title: title, markdown: markdown, url: url, author: author, published: published),
                      isPaper: isPaper, pdf: pdf)
        }

        init(page: Page, isPaper: Bool, pdf: OfflineCapture.Asset?) {
            (self.page, self.isPaper, self.pdf) = (page, isPaper, pdf)
        }
    }

    static func configuration() async throws -> WKWebViewConfiguration { try await SparkCapture.WebCapture.configuration() }

    static func allows(_ url: URL, from origin: URL) -> Bool { SparkCapture.WebCapture.allows(url, from: origin) }

    /// A page that the person asked for, including the sites with their own reader.
    func read(_ url: URL, load: Subscriptions.Load? = nil,
              capture: Clipper.WebRead? = nil,
              look: SitePages.Look? = nil) async throws -> Page {
        try await readForArchive(url, load: load, capture: capture, look: look).page
    }

    func readForArchive(_ url: URL, load: Subscriptions.Load? = nil, large: Subscriptions.Load? = nil,
                        capture: Clipper.WebRead? = nil,
                        look: SitePages.Look? = nil) async throws -> ArchivePage {
        do {
            let result = try await Clipper.captureForMac(url, load: load, large: large, capture: capture, look: look)
            return .init(page: result.page, isPaper: result.isPaper, pdf: result.pdf.map { .init(data: $0, ext: "pdf") })
        } catch let failure as CapturePolicy.Blocked {
            throw LibraryWriter.Failure("未能读取正文。" + failure.localizedDescription,
                                        isTransient: failure.status.map { $0 == 429 || $0 >= 500 } ?? false)
        } catch let failure as CapturePolicy.HTTPFailure {
            throw LibraryWriter.Failure(failure.localizedDescription, isTransient: failure.status >= 500)
        } catch let failure as CaptureFailure {
            throw LibraryWriter.Failure(failure.localizedDescription)
        }
    }

    func capture(_ url: URL, requiresBody: Bool = false, fixture: String? = nil) async throws -> Page {
        do {
            return try await SparkCapture.WebCapture().capture(url, requiresBody: requiresBody, fixture: fixture)
        } catch let failure as CapturePolicy.Blocked {
            throw LibraryWriter.Failure("未能读取正文。" + failure.localizedDescription)
        } catch let failure as CapturePolicy.HTTPFailure {
            throw LibraryWriter.Failure(failure.localizedDescription)
        } catch let failure as CaptureFailure {
            throw LibraryWriter.Failure(failure.localizedDescription)
        }
    }
}
