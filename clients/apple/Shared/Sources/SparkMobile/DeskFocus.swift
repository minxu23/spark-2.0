import Foundation
import Observation
import SparkCore

/// 「最近关注」 and 「机构观点」 for the Mac: the same writing, the same files and the same daily limit as on the phone.
/// The Mac says what was read and how its model is reached.
///
/// Off until the person turns it on. Nothing is asked while 「联网与花费」 is off.
@MainActor @Observable public final class DeskFocus {
    /// An article of the person's own.
    public struct Reading: Sendable, Equatable {
        public let id, title, source, words: String
        public let moment: Date
        public let isClipped, isMarked: Bool

        public init(id: String, title: String, source: String, words: String, moment: Date, isClipped: Bool = false, isMarked: Bool = false) {
            (self.id, self.title, self.source, self.words) = (id, title, source, words)
            (self.moment, self.isClipped, self.isMarked) = (moment, isClipped, isMarked)
        }

        var seen: FocusWriting.Seen {
            .init(key: ShelfItem.Key(kind: .doc, id: id), title: title, source: source, words: words,
                  moment: Int(moment.timeIntervalSince1970), isClipped: isClipped, isMarked: isMarked)
        }
    }

    /// How the chosen model is reached.
    public struct Model: Sendable {
        public let choice: ModelChoice
        let key: String
        let load: Assistant.Load

        public init(_ choice: ModelChoice, key: String, load: @escaping Assistant.Load) { (self.choice, self.key, self.load) = (choice, key, load) }
    }

    public let focus = RecentFocus()
    public let orgViews = OrgViews()
    public let spending = Spending()

    public init() {}

    public func open(_ folder: URL) {
        focus.open(folder)
        orgViews.open(folder)
        spending.open(folder)
    }

    /// Reading material is looked at this far back.
    public nonisolated static var window: TimeInterval { FocusWriting.window }

    public var topics: [FocusTopic] { focus.isOn ? focus.saved.topics : [] }
    public var orgs: [Org] { orgViews.orgs }
    public var problem: String? { focus.saved.problem }

    public func setSpending(on: Bool) {
        spending.turn(on: on)
        if !on { focus.turn(web: false) }
    }

    public func setFocus(on: Bool) { focus.turn(on: on) }
    public func retry() { focus.forgetTry() }
    public func addOrg(_ name: String) -> String? { orgViews.add(name) }

    /// Writes the topics of the day when it is time for that. `stillAllowed` is asked before every paid request.
    public func update(_ model: Model, now: Date = .now, quotes: [String] = [], readings: @escaping @MainActor () -> [Reading],
                       stillAllowed: @escaping @MainActor () -> Bool) {
        guard focus.isOn, spending.isOn else { return }
        // Searching the web is what that switch allows.
        if !focus.usesWeb { focus.turn(web: true) }
        guard focus.isDue(canSearch: FocusSearch.works(with: model.choice.provider), now: now) else { return }
        let client = ModelClient(choice: model.choice, key: model.key, load: spending.metered(model.load))
        focus.start(client: client, now: now) {
            .init(articles: readings().sorted { ($0.moment, $0.id) > ($1.moment, $1.id) }.map(\.seen), quotes: quotes, accounts: [])
        } stillAllowed: { [weak self] in
            self?.spending.isOn == true && stillAllowed()
        }
    }

    /// Looks at the institutions whose week is over. `naming` gives the person's articles that name one.
    public func updateOrgs(_ model: Model, now: Date = .now, naming: @escaping @MainActor (String) -> [Reading],
                           stillAllowed: @escaping @MainActor () -> Bool) {
        guard spending.isOn, !orgViews.due(now: now).isEmpty else { return }
        let client = ModelClient(choice: model.choice, key: model.key, load: spending.metered(model.load))
        orgViews.start(client: client, web: true, now: now) { name in
            .init(articles: Array(naming(name).sorted { ($0.moment, $0.id) > ($1.moment, $1.id) }.prefix(24)).map(\.seen), accounts: [])
        } stillAllowed: { [weak self] in
            self?.spending.isOn == true && stillAllowed()
        }
    }

    public var step: String? { focus.step ?? orgViews.step }

    public func settled() async {
        await focus.settled()
        await orgViews.settled()
    }
}
