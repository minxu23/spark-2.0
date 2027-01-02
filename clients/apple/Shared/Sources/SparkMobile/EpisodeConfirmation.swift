import Foundation
import SparkCore

extension Episodes {
    /// Keep source identity with the row, even when the picker moves on to another feed.
    public struct SubscriptionSource: Codable, Sendable, Equatable {
        public let id: UUID
        public let title: String
        private let settings: String

        public init(_ feed: Feed) {
            (id, title) = (feed.id, feed.title)
            // Ignore refresh timestamps and seen items. Do not copy private feed URLs into jobs.
            let fields = [feed.address, feed.feed ?? "", feed.kind, feed.group, String(feed.leavesShorts), String(feed.paused)]
            settings = SparkTransport.fingerprint(Data(fields.map { "\($0.utf8.count):\($0)" }.joined().utf8))
        }

        @MainActor public func matches(_ subscriptions: Subscriptions) -> Bool {
            guard let feed = subscriptions.feeds.first(where: { $0.id == id }) else { return false }
            return subscriptions.isDistinct(feed) && Self(feed) == self
        }
    }

    public struct SubscriptionItem: Sendable, Equatable {
        public let item: ShelfItem
        public let source: SubscriptionSource

        public init(_ item: ShelfItem, from source: SubscriptionSource) {
            (self.item, self.source) = (item, source)
        }
    }

    struct Version: Codable, Sendable, Equatable {
        let id: String
        let source: SubscriptionSource
        let revision: Int
        let digest: String
    }

    public struct SubscriptionPlan: Sendable, Equatable {
        public let review: Plan
        let versions: [Version]
        public let translationsOnly: Set<String>
    }

    struct Approval: Codable, Sendable, Equatable {
        let version: Version
        let choice: ModelChoice
        let credential: UUID
        let dailyLimit: Double
        let day: Date
        let requests: Int
        var translationOnly: Bool?
    }

    struct Reconfirm: LocalizedError {
        var translation = false
        var errorDescription: String? {
            translation ? "已保存整理结果，译文尚未补全。请回到订阅重新确认补译。" : "整理条件已变化，请回到订阅重新选择并确认整理计划。"
        }
    }

    // Only a random identifier goes into the queue. A different billing key or a
    // relaunched process cannot inherit consent from an earlier session.
    private func credentialID(_ client: ModelClient) -> UUID {
        let digest = SparkTransport.fingerprint(Data(client.key.utf8))
        if let billingIdentity, billingIdentity.digest == digest { return billingIdentity.id }
        let id = UUID()
        billingIdentity = (digest, id)
        return id
    }

    private var localSubscriptions: Subscriptions? {
        guard let session, let local = session.local, session.current === local,
              session.episodes === self, let subscriptions = session.subscriptions, subscriptions.open() else { return nil }
        return subscriptions
    }

    /// Called both when displaying the plan and on confirmation. Never replace a reviewed
    /// version with a newer one just because it still has the same ID.
    public func subscriptionPlan(_ selection: [SubscriptionItem]) async -> SubscriptionPlan? {
        guard let subscriptions = localSubscriptions, loadList(), !selection.isEmpty,
              Set(selection.map { $0.item.id }).count == selection.count else { return nil }
        session?.spending.open(library.root)
        for group in Dictionary(grouping: selection, by: { $0.source.id }).values {
            let ids = group.map { $0.item.id }
            guard !Task.isCancelled, let source = group.first?.source, source.matches(subscriptions),
                  (try? await subscriptions.owned(ids, by: [source.id])) == Set(ids) else { return nil }
        }
        var review = Plan(), versions = [Version](), repairs = Set<String>()
        for pick in selection {
            let item = pick.item
            guard !Task.isCancelled, item.kind == .doc, item.away == nil, item.source == pick.source.title,
                  let input = try? await library.subscriptionInput(item.id, from: pick.source),
                  input.version.revision == item.rev, input.material.title == item.title else { return nil }
            if job(item.id)?.isOpen == true { review.done += 1; continue }
            if input.material.writer != nil {
                guard needsTranslationRepair(item.id), input.repairText != nil else { review.done += 1; continue }
                repairs.insert(item.id)
            } else if !input.material.isWorkable || input.material.isWaiting {
                review.unfit += 1
                continue
            } else if input.material.isEpisode && input.words == nil && !input.material.isSpoken {
                // Only process local text, never fetch a new transcript after consent.
                if input.material.audio != nil { review.silent += 1 } else { review.unfit += 1 }
                continue
            }
            review.articles.append(.init(id: item.id, title: item.title))
            versions.append(input.version)
        }
        guard localSubscriptions === subscriptions, selection.allSatisfy({ $0.source.matches(subscriptions) }) else { return nil }
        return SubscriptionPlan(review: review, versions: versions, translationsOnly: repairs)
    }

    public func startSubscription(_ confirmed: SubscriptionPlan, selection: [SubscriptionItem],
                                  choice: ModelChoice, dailyLimit: Double) async -> Bool {
        let day = Calendar.current.startOfDay(for: .now)
        guard !confirmed.versions.isEmpty, let session, session.spending.isOn,
              session.spending.limit == dailyLimit, let client = assistant.client, client.choice == choice,
              await subscriptionPlan(selection) == confirmed, !Task.isCancelled,
              session.spending.isOn, !session.spending.isStopped(), session.spending.limit == dailyLimit,
              Calendar.current.startOfDay(for: .now) == day,
              let live = assistant.client, live.choice == choice, live.key == client.key,
              confirmed.versions.allSatisfy({ job($0.id)?.isOpen != true }) else { return false }
        let credential = credentialID(client)
        for (article, version) in zip(confirmed.review.articles, confirmed.versions) {
            let approval = Approval(version: version, choice: choice, credential: credential, dailyLimit: dailyLimit, day: day, requests: Self.mostQuestions,
                                    translationOnly: confirmed.translationsOnly.contains(article.id))
            add(article.id, title: article.title, approval: approval)
        }
        begin()
        return true
    }

    /// Recheck the live primary choice (a matching brief model is insufficient), not
    /// just the client retained by the task. No credentials are stored with the job.
    private func liveClient(_ job: Job, _ approval: Approval) throws -> (ModelClient, Spending) {
        guard let subscriptions = localSubscriptions, let spending = session?.spending else { throw Reconfirm() }
        spending.open(library.root)
        guard let current = self.job(job.id), current.wish == job.wish, current.state == .running,
              current.approval == approval, current.id == approval.version.id, !current.needsConfirmation,
              approval.version.source.matches(subscriptions), let client = assistant.client,
              client.choice == approval.choice, credentialID(client) == approval.credential,
              spending.isOn, spending.limit == approval.dailyLimit,
              Calendar.current.startOfDay(for: .now) == approval.day,
              approval.requests == Self.mostQuestions, (current.paid ?? 0) < approval.requests else { throw Reconfirm() }
        return (client, spending)
    }

    func confirmedClient(_ job: Job, _ approval: Approval) throws -> ModelClient {
        let (client, spending) = try liveClient(job, approval)
        // ModelClient may retry a POST internally. Meter every attempt, including those
        // retries. Spending exempts GitHub searches, which must never serve as a model.
        let metered = spending.metered({ [weak self] request in
            // A local veto after reservation must release the hold. A non-HTTP status
            // settles at zero and is translated back to Reconfirm below.
            guard let self, await self.permitSend(job, approval) else { return (Data(), -1) }
            return try await client.load(request)
        })
        return ModelClient(choice: client.choice, key: client.key) { [weak self] request in
            try Task.checkCancellation()
            guard request.url?.host()?.lowercased() != "api.github.com", let self,
                  await self.mayReserve(job, approval) else { throw Reconfirm() }
            let result = try await metered(request)
            guard result.status != -1 else { throw Reconfirm() }
            return result
        }
    }

    private func mayReserve(_ job: Job, _ approval: Approval) -> Bool {
        guard let (_, spending) = try? liveClient(job, approval) else { return false }
        return !spending.isStopped()
    }

    private func permitSend(_ job: Job, _ approval: Approval) async -> Bool {
        guard let input = try? await library.subscriptionInput(job.id, from: approval.version.source),
              input.version == approval.version, !Task.isCancelled,
              (try? liveClient(job, approval)) != nil else { return false }
        return recordRequest(job)
    }
}

extension LocalLibrary {
    struct SubscriptionInput: Sendable {
        let version: Episodes.Version
        let material: Material
        let words: Transcript?
        let made: String

        // An edited transcript is part of made.md. Its summary and attribution stay
        // outside the translation prompt. A publisher transcript lives below made.md.
        var repairText: (prefix: String, text: String)? {
            guard material.isEpisode, !material.isWaiting, !made.isEmpty else { return nil }
            guard words != nil else { return ("", material.text) }
            let marker = "## 整理稿\n\n*由 "
            guard let heading = made.range(of: marker),
                  made[heading.upperBound...].range(of: marker) == nil,
                  let attribution = made[heading.upperBound...].range(of: "可能有改写或翻译误差。*\n\n") else { return nil }
            return (String(made[..<attribution.upperBound]), String(made[attribution.upperBound...]))
        }
    }

    /// Read the exact prompt inputs and their version in one library actor turn.
    /// Stored transcripts and some metadata can change without bumping the article revision.
    func subscriptionInput(_ id: String, from source: Episodes.SubscriptionSource) throws -> SubscriptionInput {
        guard try owned([id], by: [source.id]).contains(id),
              let entry = entries[id], entry.feed == source.id, entry.source == source.title,
              let material = try material(id) else { throw Episodes.Reconfirm() }
        let made = entry.writer == nil ? "" : Self.parts(of: try text(entry), in: folder(id)).made
        let transcript = material.hasWords ? try words(of: id) : nil
        guard !material.hasWords || transcript != nil else { throw Episodes.Reconfirm() }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var data = try encoder.encode(entry)
        data.append(try encoder.encode(transcript))
        if entry.writer != nil { data.append(try encoder.encode(made)) }
        data.append(contentsOf: material.text.utf8)
        let version = Episodes.Version(id: id, source: source, revision: entry.rev, digest: SparkTransport.fingerprint(data))
        return SubscriptionInput(version: version, material: material, words: transcript, made: made)
    }

    func finishReviewed(_ id: String, version: Episodes.Version?, made: String, tldr: String, writer: String,
                        translations: [String: String]) throws -> (title: String, rev: Int)? {
        if let version, try subscriptionInput(id, from: version.source).version != version { throw Episodes.Reconfirm() }
        return try finish(id, made: made, tldr: tldr, writer: writer, translations: translations)
    }
}

extension Episodes {
    /// A new consent can choose another model. Never rely on its answer cache to
    /// avoid paying for an existing summary, edited transcript or translated batch.
    func repairTranslation(_ input: LocalLibrary.SubscriptionInput, with client: ModelClient) async throws -> String {
        guard let target = input.repairText else { throw Reconfirm() }
        let id = input.version.id
        let pieces = await Task.detached { ArticleTranslation.pieces(target.text) }.value
        let places = pieces.indices.filter {
            let piece = pieces[$0]
            return piece.wants && piece.source.count <= 12_000 && !TranslationRule.isStageCue(piece.source)
        }
        guard !places.isEmpty else { return "没有需要补译的段落" }
        step(id, "正在补译\(places.count)段")
        let language = input.words?.language ?? ArticleTranslation.sourceLanguage(target.text)
        let (found, problem) = try await SpeechScript.translated(places.map { pieces[$0].source },
            langName: SpeechScript.langName(language), ask: ask(.article(id), client))
        try Task.checkCancellation()
        if problem is Reconfirm { throw Reconfirm() }
        var translated = [Int: String]()
        for (number, text) in found where places.indices.contains(number - 1) {
            let place = places[number - 1]
            if ArticleTranslation.fits(text, pieces[place]) { translated[place] = SpeechScript.zhPunctuation(text) }
        }
        guard !translated.isEmpty else {
            if let problem { throw problem }
            throw Reconfirm(translation: true)
        }
        let updated = ArticleTranslation.joined(pieces, translated)
        let saved = try await library.saveTranslation(input.version, updated: updated)
        await look(id)
        await session?.local?.changed(.init(kind: .doc, id: id), title: saved.title, rev: saved.rev)
        guard translated.count == places.count else { throw Reconfirm(translation: true) }
        return "已补译\(translated.count)段"
    }
}

extension LocalLibrary {
    /// Verify and replace in the same actor turn. Keep the writer of the original
    /// summary even when the newly confirmed translator is a different model.
    func saveTranslation(_ version: Episodes.Version, updated: String) throws -> (title: String, rev: Int) {
        let id = version.id
        let input = try subscriptionInput(id, from: version.source)
        guard input.version == version, let target = input.repairText, let entry = entries[id],
              let writer = entry.writer else { throw Episodes.Reconfirm() }
        if input.words == nil {
            guard case .written(let title, let rev) = try rewrite(id, target.text, to: updated) else { throw Episodes.Reconfirm() }
            return (title, rev)
        }
        guard let result = try finish(id, made: target.prefix + EpisodePrompt.contained(updated),
                                      tldr: entry.summary, writer: writer) else { throw Episodes.Reconfirm() }
        return result
    }
}
