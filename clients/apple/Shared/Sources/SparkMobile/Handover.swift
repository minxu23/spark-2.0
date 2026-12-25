import Foundation
import SparkCore

/// Going on at another device of the same person. Only a short-lived reference travels between them,
/// so a device with another account learns nothing.
extension ReaderPage {
    /// Nil when this article cannot be handed over now.
    public func handOver() async -> SparkHandoffPayload? {
        guard let connection, connection.canHandOver, document != nil else { return nil }
        // The other device starts at the place that the service knows.
        await report()
        guard let now = saved ?? document, !connection.ended else { return nil }
        return try? await connection.writer.handOver(.reading, .resource(kind: item.kind, id: item.id), version: now.version, rev: now.rev)
    }
}

extension Connection {
    var canHandOver: Bool { canWrite && info.continuity?.supportsHandoff == true }

    /// The same for a discussion that is on the screen.
    public func handOver(review id: String) async -> SparkHandoffPayload? {
        guard canHandOver, info.continuity?.supportsReview == true, let session = review(id).value else { return nil }
        return try? await writer.handOver(.review, .session(id: id), version: session.version, rev: nil)
    }
}

extension MobileSession {
    /// Where a device goes that takes over.
    public enum Destination: Sendable, Equatable {
        case article(ShelfItem.Key)
        case review(String)
        case tasks
    }

    /// Another device handed something over. It waits until this one is connected.
    public func take(_ handoff: SparkHandoffPayload?) {
        (destination, handoffProblem) = (nil, nil)
        guard let handoff else { return handoffProblem = "另一台设备的 Spark 版本不同，接不过来。请更新后再试。" }
        waitingHandoff = handoff
        guard connection != nil || isConnecting else {
            waitingHandoff = nil
            return handoffProblem = Self.pairFirst
        }
        Task { await followHandoff() }
    }

    func followHandoff() async {
        guard let connection, let handoff = waitingHandoff else { return }
        waitingHandoff = nil
        guard handoff.workspace == connection.info.workspace else { return handoffProblem = "另一台设备连的是别的 Spark 空间，这里打不开。" }
        do {
            let found = try await connection.client.resolve(handoff)
            guard connection === self.connection else { return }
            switch (found.type, found.target.id) {
            case (.reading, let id?):
                guard let kind = ResourceKind(rawValue: found.target.kind) else { throw ReadingProblem.unreadable }
                let key = ShelfItem.Key(kind: kind, id: id)
                // Names it, so that a page can open.
                guard await connection.item(key) != nil, connection === self.connection else { throw ReadingProblem.unreachable }
                connection.page(key)?.followOtherDevice()
                destination = .article(await shown(key, of: connection))
            // These belong to the service.
            case (.review, let id?):
                showService()
                destination = .review(id)
            case (.task, _):
                showService()
                destination = .tasks
            default: throw ReadingProblem.unreadable
            }
        } catch {
            guard connection === self.connection else { return }
            handoffProblem = if case .refused(404, _) = error as? ReadingProblem {
                "这次接力已经过期，或者你看不到那份资料。可以在书架的「最近打开」里找。"
            } else { "没有接过来。" + Self.message(error) }
            await check(error, from: connection)
        }
    }

    /// The name of an article of the service on the screen, which shows it among those of this phone.
    private func shown(_ key: ShelfItem.Key, of connection: Connection) async -> ShelfItem.Key {
        guard library != nil else { return key }
        showLibrary()
        guard let guests = local?.guests, guests.service === connection else { return key }
        await guests.learn(connection.listed(ShelfItem(kind: key.kind, id: key.id, title: "", rev: 0, updated: 0)))
        return key.away
    }

    /// The screens are there now, or the person has read the message.
    public func finishHandoff() { (destination, handoffProblem) = (nil, nil) }
}
