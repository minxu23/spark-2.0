import Foundation
import Observation
import SparkCore

/// What a failed request means for the open review.
enum ReviewFailure: Equatable {
    /// Access is not in doubt. Keep the page and let the user retry.
    case retry
    /// Another version was saved. Load it and keep the user's text.
    case changed
    /// Access, sources or references can't be confirmed. Hide the remote material.
    case denied

    init(_ error: Error) {
        switch error {
        case is URLError: self = .retry
        case RemoteReview.Failure.changed: self = .changed
        case let failure as ServiceConnection.Failure:
            switch failure.code {
            case 409: self = .changed
            case 0, 408, 429, 500...599: self = .retry
            default: self = .denied
            }
        default: self = .denied
        }
    }
}

/// Text the user typed but did not save. It stays in memory for the same account until the app quits.
@MainActor @Observable final class ReviewUnsaved {
    struct Entry: Identifiable, Equatable {
        let id = UUID()
        let session: String?
        let text: String
    }

    static let shared = ReviewUnsaved()
    private var accounts = [String:[Entry]]()
    var count: Int { accounts.values.reduce(0) { $0 + $1.count } }

    static func account(_ link: ServiceLink) -> String {
        [link.api.endpoint.absoluteString, link.info.service, link.info.workspace, link.info.member]
            .joined(separator: "\n")
    }

    func entries(_ account: String) -> [Entry] { accounts[account] ?? [] }

    /// Text set aside after the given entries were listed.
    func added(since known: Set<UUID>, account: String) -> [Entry] {
        entries(account).filter { !known.contains($0.id) }
    }

    func keep(_ text: String, session: String?, account: String) {
        guard SparkText.hasVisibleText(text),
              !entries(account).contains(where: { $0.session == session && $0.text == text }) else { return }
        accounts[account, default: []].append(.init(session: session, text: text))
    }

    func take(session: String, account: String) -> String? {
        guard let entry = entries(account).last(where: { $0.session == session }) else { return nil }
        remove(entry, account: account)
        return entry.text
    }

    func remove(_ entry: Entry, account: String) {
        accounts[account]?.removeAll { $0.id == entry.id }
    }
}
