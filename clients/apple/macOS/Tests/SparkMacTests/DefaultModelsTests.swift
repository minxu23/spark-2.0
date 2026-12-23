import Foundation
import Testing
@testable import SparkMac

@MainActor struct DefaultModelsTests {
    @Test func foregroundDefaultsSurviveReopening() throws {
        let suite = "defaults." + UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName:testSuite(suite)))
        defer { prefs.removePersistentDomain(forName:testSuite(suite)) }
        let location = try LibraryLocation(WorkflowTests().root())
        let jobs = LibraryJobs(location, defaults:prefs)
        #expect(jobs.target(.answer).provider == .local)
        jobs.installModelDefaultsIfNeeded()
        let next = LibraryJobs(location,defaults:prefs)
        for role in ModelRole.allCases {
            let expected = [ModelRole.answer,.summary,.translation].contains(role)
                ? "anthropic/claude-haiku-5.5" : "anthropic/claude-sonnet-5.5"
            for entry in [jobs,next] {
                #expect(entry.target(role).provider == .router)
                #expect(entry.target(role).model == expected)
                #expect(ModelUsage.reference(entry.target(role)) != nil)
            }
        }
        next.setProvider(.local,for:.episode)
        next.setModel("offline",for:.episode)
        next.setProvider(nil,for:.translation)
        let restored = LibraryJobs(location,defaults:prefs)
        restored.installModelDefaultsIfNeeded()
        #expect(restored.target(.translation).model == "offline")
        #expect(restored.target(.episode).provider == .local)
    }

    @Test func oldLocalSelectionIsProtected() throws {
        let suite = "old." + UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName:testSuite(suite)))
        defer { prefs.removePersistentDomain(forName:testSuite(suite)) }
        let location = try LibraryLocation(WorkflowTests().root())
        let original = LibraryJobs(location,defaults:prefs)
        original.model = "private"
        let jobs = LibraryJobs(location, defaults:prefs)
        jobs.installModelDefaultsIfNeeded()
        #expect(jobs.target(.answer).model == "private")
        #expect(jobs.target(.episode).provider == .local)
    }
}

extension DefaultModelsTests {
    @Test func explicitFollowWithoutOtherSettingsIsPreserved() throws {
        let suite = "follow." + UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName:testSuite(suite)))
        defer { prefs.removePersistentDomain(forName:testSuite(suite)) }
        let location = try LibraryLocation(WorkflowTests().root())
        let original = LibraryJobs(location,defaults:prefs)
        original.setProvider(nil,for:.episode)
        let next = LibraryJobs(location,defaults:prefs)
        next.installModelDefaultsIfNeeded()
        #expect(next.episodeProvider == nil)
        #expect(next.episodeTarget.provider == .local)
    }

    @Test func scheduledRefreshDoesNotSeedCloudDefaults() throws {
        let suite = "scheduled." + UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName:testSuite(suite)))
        defer { prefs.removePersistentDomain(forName:testSuite(suite)) }
        let location = try LibraryLocation(WorkflowTests().root())
        let old = LibraryJobs(location,defaults:prefs)
        old.daily = true
        let worker = LibraryJobs(location,defaults:prefs)
        #expect(worker.daily)
        #expect(worker.episodeTarget.provider == .local)
        let foreground = LibraryJobs(location,defaults:prefs)
        foreground.installModelDefaultsIfNeeded()
        #expect(foreground.episodeTarget.provider == .router)
        #expect(foreground.daily)
    }
}
