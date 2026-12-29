import Darwin
import Foundation
import Testing
@testable import SparkMac

struct YouTubeGateTests {
    @Test func backoffDoublesAndCaps() {
        let now: Int64 = 1_700_000_000_000
        var state = YouTubeGate.State()
        let delays: [Int64] = [60_000, 120_000, 240_000, 300_000, 300_000]
        for (index, delay) in delays.enumerated() {
            state.finish(at: now, blocked: true)
            #expect(state.next == now + delay)
            #expect(state.streak == min(index + 1, 4))
        }
    }

    @Test func onlyFailuresThatPauseYouTubeIncreaseBackoff() async throws {
        let cases: [(String, LibraryWriter.Failure.SourceIssue, Bool)] = [
            ("HTTP Error 429", .limited, true),
            ("HTTP Error 401", .access, true),
            ("HTTP Error 403", .access, true),
            ("Sign in to confirm you’re not a bot", .access, true),
            ("Sign in to view this video", .access, false),
            ("Private video", .access, false)
        ]
        for (message, issue, pauses) in cases {
            let fixture = try Fixture()
            defer { fixture.cleanUp() }
            try fixture.seed("0 1\n")

            let failure = YouTubeCaptions.failure("字幕", message)
            #expect(failure.sourceIssue == issue, "\(message)")
            #expect(failure.pauseYouTube == pauses, "\(message)")
            let before = epochMilliseconds()
            do {
                let _: Int = try await fixture.gate.perform(resetOnSuccess: true) {
                    throw failure
                }
                Issue.record("The gate must propagate the operation error")
            } catch let error as LibraryWriter.Failure {
                #expect(error.sourceIssue == issue, "\(message)")
                #expect(error.pauseYouTube == pauses, "\(message)")
                #expect(error.errorDescription == failure.errorDescription, "\(message)")
            }

            try fixture.expectState(streak: pauses ? 2 : 1, delay: pauses ? 120_000 : 5_000,
                                    between: before...epochMilliseconds())
        }
    }

    @Test(arguments: [false, true])
    func roundTripsPythonState(resetOnSuccess: Bool) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        // Python _reserve with time_ns = 1_700_000_000_000_000_000, seconds = 5, streak = 3.
        try fixture.seed("1700000005000 3\n")
        let originalInode = try fixture.inode()

        let before = epochMilliseconds()
        let result = try await fixture.gate.perform(resetOnSuccess: resetOnSuccess) { 42 }
        #expect(result == 42)
        try fixture.expectState(streak: resetOnSuccess ? 0 : 3, delay: 5_000,
                                between: before...epochMilliseconds())
        let finalInode = try fixture.inode()
        #expect(finalInode == originalInode)
    }

    @Test func successfulExitWithoutAFileKeepsBackoff() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.seed("0 2\n")
        do {
            _ = try await Transcription.downloadCaptions("/usr/bin/true", arguments: [], timeout: 3,
                folder: fixture.home, track: .init(code: "en", manual: true), duration: 900, gate: fixture.gate)
            Issue.record("Accepted a missing subtitle file")
        } catch is LibraryWriter.Failure {}
        let state = try String(contentsOf: fixture.lock, encoding: .utf8)
        #expect(state.hasSuffix(" 2\n"))
    }

    @Test func successfulExitCannotHideThrottleWarning() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let binary = fixture.home.appendingPathComponent("downloader")
        try Data("#!/bin/sh\necho 'WARNING: HTTP Error 429' >&2\nexit 0\n".utf8).write(to:binary)
        try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:binary.path)
        do {
            try await Transcription.command(binary.path,[],timeout:3,youtube:.captions,gate:fixture.gate)
            Issue.record("Unexpected success after 429")
        } catch let error as LibraryWriter.Failure {
            #expect(error.sourceIssue == .limited)
        }
        let state = try String(contentsOf:fixture.lock,encoding:.utf8)
        #expect(state.hasSuffix(" 1\n"))
    }

    @Test func concurrentGatesSerializeOperations() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }

        async let first = runTimedOperation(in: fixture)
        async let second = runTimedOperation(in: fixture)
        let (firstWindow, secondWindow) = try await (first, second)
        let (earlier, later) = firstWindow.lowerBound < secondWindow.lowerBound
            ? (firstWindow, secondWindow) : (secondWindow, firstWindow)
        #expect(earlier.upperBound.duration(to: later.lowerBound) >= .seconds(5))
    }

    @Test func cancellingDuringCooldownPreservesStateAndReleasesLock() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let initialState = "\(epochMilliseconds() + 300_000) 2\n"
        try fixture.seed(initialState)

        let probe = try FileHandle(forUpdating: fixture.lock)
        defer { try? probe.close() }
        let waiter = Task {
            try await fixture.gate.perform {
                Issue.record("A cancelled waiter must never start the operation")
            }
        }
        defer { waiter.cancel() }

        // Wait until the gate owns the inode, so cancellation occurs during its cooldown.
        let deadline = ContinuousClock.now + .seconds(3)
        while true {
            let result = flock(probe.fileDescriptor, LOCK_EX | LOCK_NB)
            if result != 0 {
                let lockError = errno
                try #require(lockError == EWOULDBLOCK)
                break
            }
            _ = flock(probe.fileDescriptor, LOCK_UN)
            try #require(ContinuousClock.now < deadline)
            try await Task.sleep(for: .milliseconds(10))
        }

        waiter.cancel()
        await #expect(throws: CancellationError.self) { try await waiter.value }
        let finalState = try Data(contentsOf: fixture.lock)
        #expect(finalState == Data(initialState.utf8))
        let reacquired = flock(probe.fileDescriptor, LOCK_EX | LOCK_NB)
        #expect(reacquired == 0)
    }

    @Test(arguments: [false, true])
    func rejectsSymlinkWithoutTouchingTarget(linkDirectory: Bool) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let targetDirectory = fixture.home.appendingPathComponent("target", isDirectory: true)
        try FileManager.default.createDirectory(at: targetDirectory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let target = targetDirectory.appendingPathComponent(fixture.lock.lastPathComponent)
        let initialState = Data("0 2\n".utf8)
        try initialState.write(to: target)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)

        let link = linkDirectory ? fixture.directory : fixture.lock
        if linkDirectory {
            // Replace only the empty directory created by this test.
            try FileManager.default.removeItem(at: fixture.directory)
        }
        let destination = linkDirectory ? targetDirectory : target
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: destination)

        await #expect(throws: (any Error).self) {
            try await fixture.gate.perform {
                Issue.record("A symlink must not admit the operation")
            }
        }
        let remainingDestination = try FileManager.default.destinationOfSymbolicLink(atPath: link.path)
        #expect(remainingDestination == destination.path)
        let finalState = try Data(contentsOf: target)
        #expect(finalState == initialState)
    }

    private func runTimedOperation(in fixture: Fixture) async throws -> ClosedRange<ContinuousClock.Instant> {
        try await fixture.gate.perform {
            let start = ContinuousClock.now
            let probe = try FileHandle(forUpdating: fixture.lock)
            defer { try? probe.close() }
            let result = flock(probe.fileDescriptor, LOCK_EX | LOCK_NB)
            let lockError = errno
            #expect(result == -1 && lockError == EWOULDBLOCK)
            try await Task.sleep(for: .milliseconds(100))
            return start...ContinuousClock.now
        }
    }

    private func epochMilliseconds() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1_000)
    }

    private struct Fixture: Sendable {
        let home: URL

        var directory: URL { home.appendingPathComponent(".cache/spark2", isDirectory: true) }
        var lock: URL { directory.appendingPathComponent("youtube-v1.lock") }
        var gate: YouTubeGate { YouTubeGate(directory: directory) }

        init() throws {
            home = FileManager.default.temporaryDirectory.appendingPathComponent(
                "YouTubeGateTests-\(UUID().uuidString)", isDirectory: true
            )
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
            } catch {
                cleanUp()
                throw error
            }
        }

        func cleanUp() {
            try? FileManager.default.removeItem(at: home)
        }

        func seed(_ state: String) throws {
            try Data(state.utf8).write(to: lock)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: lock.path)
        }

        func inode() throws -> UInt64 {
            let attributes = try FileManager.default.attributesOfItem(atPath: lock.path)
            return try #require((attributes[.systemFileNumber] as? NSNumber)?.uint64Value)
        }

        func expectState(streak: Int, delay: Int64, between times: ClosedRange<Int64>) throws {
            let bytes = try Data(contentsOf: lock)
            let timestamp = try #require(String(decoding: bytes, as: UTF8.self).split(separator: " ").first)
            let next = try #require(Int64(timestamp))
            // Match Python's full-file grammar, including its single space and trailing newline.
            #expect(bytes == Data("\(next) \(streak)\n".utf8))
            #expect(times.contains(next - delay - 1))
        }
    }
}
