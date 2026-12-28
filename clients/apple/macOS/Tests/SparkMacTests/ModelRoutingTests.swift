import Foundation
import Testing
@testable import SparkMac

struct ModelRoutingTests {
    @MainActor @Test func independentRolesAndMigration() throws {
        let suite = "routes." + UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName:testSuite(suite)))
        let root = try WorkflowTests().root()
        defer { prefs.removePersistentDomain(forName:testSuite(suite)); try? FileManager.default.removeItem(at:root) }
        let location = try LibraryLocation(root)
        let jobs = LibraryJobs(location,defaults:prefs)
        jobs.provider = .router
        jobs.model = "old"
        jobs.planner = "old-plan"
        jobs.episodeProvider = .local
        jobs.summaryModel = "local-episode"
        let restored = LibraryJobs(location,defaults:prefs)
        #expect(restored.target(.planner).model == "old-plan")
        #expect(restored.target(.report).model == "old")
        #expect(restored.target(.translation).model == "local-episode")
        #expect(restored.target(.summary).model != "local-episode")
        for role in ModelRole.allCases {
            restored.setProvider(role == .episode ? .router : .claude,for:role)
            restored.setModel("model-" + role.rawValue,for:role)
        }
        let next = LibraryJobs(location,defaults:prefs)
        for role in ModelRole.allCases {
            #expect(next.target(role).model == "model-" + role.rawValue)
        }
        next.setProvider(nil,for:.planner)
        next.setProvider(nil,for:.quality)
        next.setProvider(nil,for:.translation)
        #expect(next.target(.planner) == next.target(.answer))
        #expect(next.target(.quality) == next.target(.summary))
        #expect(next.target(.translation) == next.target(.episode))
    }

    @MainActor @Test func providerlessReviewModelsUseRouterAndExplicitProviderWins() async throws {
        let suite = testSuite("legacy-review." + UUID().uuidString)
        let prefs = try #require(UserDefaults(suiteName: suite))
        let root = try WorkflowTests().root()
        defer {
            prefs.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let location = try LibraryLocation(root)
        let prefix = "spark2.subscriptions." + LibraryWriter.hash(location.storageID)
        let name = "anthropic/claude-sonnet-5.5"
        prefs.set("", forKey: prefix + ".provider")
        prefs.set(" " + name + " ", forKey: prefix + ".model.Ollama")
        prefs.set(name, forKey: prefix + ".planner.Ollama")
        prefs.set(["planner": ""], forKey: prefix + ".modelRoutes")

        let jobs = LibraryJobs(location, defaults: prefs)
        jobs.installModelDefaultsIfNeeded()
        let inferred = ReviewScope.Targets.review(in: jobs, deepResearch: false)
        #expect(inferred.response.provider == .router)
        #expect(inferred.response.model == name)
        #expect(inferred.planner == inferred.response)

        jobs.setProvider(.local, for: .answer)
        #expect(jobs.target(.answer).provider == .local)
        #expect(jobs.target(.answer).model == name)
        jobs.setProvider(.claude, for: .answer)
        jobs.setModel(name, for: .answer)
        jobs.setProvider(.claude, for: .planner)
        jobs.setModel(name, for: .planner)
        let reopened = LibraryJobs(location, defaults: prefs)
        let explicit = ReviewScope.Targets.review(in: reopened, deepResearch: false)
        #expect(explicit.response.provider == .claude)
        #expect(explicit.planner == explicit.response)

        for target in [inferred.response, explicit.response] {
            let isRouter = target.provider == .router
            let endpoint = isRouter ? "https://openrouter.ai/api/v1/chat/completions" : "https://api.anthropic.com/v1/messages"
            try await target.test(send: { @Sendable request in
                #expect(request.url?.absoluteString == endpoint)
                let body = try #require(request.httpBody)
                let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
                #expect(json["model"] as? String == name)
                #expect(request.value(forHTTPHeaderField: "Authorization") == (isRouter ? "Bearer fixture-router" : nil))
                #expect(request.value(forHTTPHeaderField: "x-api-key") == (isRouter ? nil : "fixture-anthropic"))
                let reply = isRouter ? #"{"choices":[{"message":{"content":"OK"}}]}"# : #"{"content":[{"text":"OK"}]}"#
                return (Data(reply.utf8), 200)
            }, credentials: { @Sendable provider in
                #expect(provider == target.provider)
                return isRouter ? "fixture-router" : "fixture-anthropic"
            })
        }

        reopened.setProvider(nil, for: .planner)
        #expect(reopened.target(.planner) == explicit.response)
    }

    @MainActor @Test func legacyReviewRequiresKnownVendorAndNoExplicitProvider() throws {
        let suite = testSuite("legacy-local." + UUID().uuidString)
        let prefs = try #require(UserDefaults(suiteName: suite))
        let root = try WorkflowTests().root()
        defer {
            prefs.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let location = try LibraryLocation(root)
        let jobs = LibraryJobs(location, defaults: prefs)
        for name in ["team/private", "library/qwen:8b", "qwen/local:7b", "openai/", "google/a/b", "anthropic/a b"] {
            jobs.model = name
            jobs.planner = name
            let targets = ReviewScope.Targets.review(in: jobs, deepResearch: false)
            #expect(targets.response.provider == .local)
            #expect(targets.planner?.provider == .local)
            #expect(targets.response.model == name && targets.planner?.model == name)
        }
        jobs.model = "openai/gpt-4o-mini"
        jobs.planner = "google/gemini-3.8-flash"
        #expect(jobs.target(.answer).provider == .router)
        #expect(jobs.target(.planner).provider == .router)
        jobs.setProvider(.local, for: .answer)
        let reopened = LibraryJobs(location, defaults: prefs)
        #expect(reopened.target(.answer).provider == .local)
        #expect(reopened.target(.planner).provider == .local)
    }

    @MainActor @Test func confirmingInferredProviderPreservesBothLegacyModelsOnReopen() throws {
        let suite = testSuite("legacy-inferred." + UUID().uuidString)
        let prefs = try #require(UserDefaults(suiteName:suite))
        defer { prefs.removePersistentDomain(forName:suite) }
        let location = try LibraryLocation(WorkflowTests().root())
        let key = "spark2.subscriptions." + LibraryWriter.hash(location.storageID)
        prefs.set("openai/gpt-4o-mini",forKey:key+".model.Ollama")
        prefs.set("google/gemini-3.8-flash",forKey:key+".planner.Ollama")
        let jobs = LibraryJobs(location,defaults:prefs)
        let inferred = ReviewScope.Targets.review(in:jobs,deepResearch:false)
        #expect(inferred.response.provider == .router)
        #expect(inferred.planner?.provider == .router)
        jobs.setProvider(.router,for:.planner)
        let reopened = LibraryJobs(location,defaults:prefs)
        #expect(ReviewScope.Targets.review(in:reopened,deepResearch:false) == inferred)
        reopened.setProvider(nil,for:.planner)
        prefs.set([:],forKey:key+".modelRoutes")
        let unconfirmed = LibraryJobs(location,defaults:prefs)
        unconfirmed.setProvider(.router,for:.answer)
        let explicit = LibraryJobs(location,defaults:prefs)
        #expect(ReviewScope.Targets.review(in:explicit,deepResearch:false) == inferred)
    }

    @Test func compatibleIsolationAndProtocol() async throws {
        let first = "https://example.org/v1"
        let second = "https://example.org/other"
        let target = ModelConnection(provider:.compatible,model:"sample",base:first)
        for bad in ["http://example.org","https://a:b@example.org","https://example.org?token=a",
                    "https://example.org/#abc","https://example.org/../v1","https://example.org/v1/chat/completions"] {
            #expect(throws:LibraryWriter.Failure.self) { try CompatibleEndpoint.validate(bad) }
        }
        #expect(try CompatibleEndpoint.validate(first + "/") == first)
        let one = ModelKeyStore(.compatible, base:first)
        let two = ModelKeyStore(.compatible, base:second)
        #expect(one.fileLabel != two.fileLabel && one.environmentName != two.environmentName)
        #expect(one.preferenceKey != two.preferenceKey)
        #expect(ModelUsage.key(target) != ModelUsage.key(.init(provider:.compatible,model:"sample",base:second)))
        try await target.test(send:{ request in
            #expect(request.url?.absoluteString == first + "/chat/completions")
            #expect(request.value(forHTTPHeaderField:"Authorization") == "Bearer synthetic")
            #expect(request.value(forHTTPHeaderField:"x-api-key") == nil)
            return (Data(#"{"choices":[{"message":{"content":"OK"}}]}"#.utf8),200)
        },credentials:{ _ in "synthetic" })
    }

    @Test func catalogCoverage() {
        for provider in [ModelService.router,.claude] {
            for model in provider.suggestedModels {
                #expect(ModelUsage.reference(.init(provider:provider,model:model)) != nil)
            }
        }
        #expect(ModelUsage.reference(.init(provider:.compatible,model:"claude-sonnet-5-5")) == nil)
        #expect(Subscription(title:"sample",kind:"会议",url:URL(string:"https://example.org")!,format:"youtube").usesEpisodeModel)
    }
}

extension ModelRoutingTests {
    @Test func privateNotesNeverJoinCloudTranscript() throws {
        let original = "Synthetic transcript."
        let text = "---\nspark_transcript_sha256: " + LibraryWriter.hash(original) + "\n---\n# Title\n\n## 整理稿\n\n" + original + "\n"
        try EpisodeNotes.verifyCloudTranslation(text)
        #expect(throws: LibraryWriter.Failure.self) {
            try EpisodeNotes.verifyCloudTranslation(text + "\n## 私人笔记\n不应发送。")
        }
    }

    @Test func multilineSummaryRequiresManualReview() {
        for summary in ["\"前行\n次行\"","'第一行\n  第二行'","标题\n  续行","|\n  续行"] {
            #expect(throws: LibraryIssue.self) {
                try ContentProcessing.Document(path:"paper.md", original:"---\ntldr: " + summary + "\n---\n正文")
            }
        }
    }

    @Test func customGatewayCannotRefundItself() async throws {
        let target = ModelConnection(provider:.compatible,model:"test",base:"https://example.org/v1")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let store = ModelUsage.Store(directory:root)
        try store.update {
            $0.limit = 1
            $0.rates[ModelUsage.key(target)] = .init(input:1,output:6000)
        }
        let request = try ModelService.compatible.request(model:"test",prompt:"example",token:"synthetic",maxTokens:100,base:target.base)
        _ = try await store.perform(target,request:request) { _ in
            (Data(#"{"usage":{"cost":0,"prompt_tokens":1,"completion_tokens":1}}"#.utf8),200)
        }
        do {
            _ = try await store.perform(target,request:request) { _ in
                Issue.record("Budget gate bypassed"); return (Data(),200)
            }
            Issue.record("Expected budget rejection")
        } catch is ModelUsage.Failure {}
    }
}
