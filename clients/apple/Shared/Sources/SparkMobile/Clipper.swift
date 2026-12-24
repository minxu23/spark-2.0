import Foundation
import Observation
import SparkCapture
import SparkCore

/// Reads the text of collected web pages into the library of this phone, one after the other.
/// Without a network they wait. A page that refuses says why, and the person may ask again.
@MainActor @Observable public final class Clipper {
    public typealias Read = @MainActor (URL) async throws -> (title: String, text: String)

    public enum State: Sendable, Equatable {
        case reading, waiting
        case failed(String)
    }

    public nonisolated static let page: Read = {
        let page = try await WebCapture().capture($0, requiresBody: true)
        return (page.title, page.markdown)
    }

    /// Articles whose text is still missing.
    public private(set) var states = [String: State]()
    @ObservationIgnored weak var connection: Connection?
    @ObservationIgnored private let library: LocalLibrary
    @ObservationIgnored private let read: Read
    @ObservationIgnored private var running = false
    @ObservationIgnored private var again = false
    /// How often a page did not answer since Spark was opened.
    @ObservationIgnored private var tries = [String: Int]()
    /// Articles in a row that could not be opened. All of them are closed while the phone is locked.
    @ObservationIgnored private var closed = 0
    /// The article that is open, which goes before the others.
    @ObservationIgnored private var wanted: String?

    init(library: LocalLibrary, read: @escaping Read) { (self.library, self.read) = (library, read) }

    /// Tells the screen why the text of this article is missing.
    public func look(_ id: String) async {
        guard states[id] != .reading, let page = try? await library.page(id) else {
            if states[id] != .reading { states[id] = nil }
            return
        }
        guard states[id] != .reading else { return }
        states[id] = switch page { case .waiting: .waiting; case .failed(_, let reason): .failed(reason) }
        if case .waiting = page {
            wanted = id
            Task { await run() }
        }
    }

    public func retry(_ id: String) async {
        try? await library.tryAgain(id)
        states[id] = .waiting
        tries[id] = nil
        await run()
    }

    public func run() async {
        guard !running else { again = true; return }
        (running, closed) = (true, 0)
        defer { running = false }
        repeat {
            again = false
            var rest = (try? await library.waiting()) ?? []
            while !rest.isEmpty {
                guard !Task.isCancelled else { return }
                let (id, address) = rest.remove(at: rest.firstIndex { $0.id == wanted } ?? 0)
                guard await clip(id, address) else { return }
            }
        } while again
    }

    /// False when there is no network, so the others would only wait as well.
    private func clip(_ id: String, _ address: String) async -> Bool {
        guard var parts = URLComponents(string: address) else { return true }
        // Nearly every page that is named without encryption also has it.
        if parts.scheme?.lowercased() == "http" { parts.scheme = "https" }
        states[id] = .reading
        do {
            guard let url = parts.url else { throw URLError(.badURL) }
            let page = try await read(url)
            guard let new = try await library.arrived(id, title: page.title, text: page.text) else {
                states[id] = nil
                return true
            }
            states[id] = nil
            await connection?.changed(.init(kind: .doc, id: id), title: new.title, rev: new.rev)
        } catch is LocalLibrary.Problem {
            states[id] = .waiting
            closed += 1
            return closed < 2
        } catch is CancellationError {
            states[id] = .waiting
            return false
        } catch {
            if Subscriptions.isOffline(error) {
                states[id] = .waiting
                return false
            }
            // A weak network looks like this. The others go on, and this one is asked again when Spark is opened.
            if let error = error as? URLError, [.networkConnectionLost, .timedOut, .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost].contains(error.code), tries[id, default: 0] < 2 {
                tries[id, default: 0] += 1
                states[id] = .waiting
                return true
            }
            let reason = (error as? CaptureFailure)?.localizedDescription ?? "网页没有打开，请检查网络和地址后重试。"
            let new = try? await library.missed(id, reason)
            states[id] = .failed(reason)
            if let new { await connection?.changed(.init(kind: .doc, id: id), title: new.title, rev: new.rev) }
        }
        return true
    }
}
