//
//  LiveUpdatesTests.swift
//  xBillTests
//
//  LIVE-02/03. The loop the group screen, Friends and Activity use to stay live. The subscribe
//  closure is the seam: these tests hand it streams they control, so nothing touches Supabase.
//

import Foundation
import Testing
@testable import xBill

@MainActor
private final class Harness {
    var failuresRemaining = 0
    private(set) var attempts = 0
    private(set) var continuations: [AsyncStream<Void>.Continuation] = []
    private(set) var changes = 0

    func subscribe() async throws -> AsyncStream<Void> {
        attempts += 1
        if failuresRemaining > 0 {
            failuresRemaining -= 1
            throw URLError(.notConnectedToInternet)
        }
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        continuations.append(continuation)
        return stream
    }

    func start() -> Task<Void, Never> {
        Task { @MainActor in
            await LiveUpdates.run(label: "test", retryDelay: { _ in .milliseconds(5) }) {
                try await self.subscribe()
            } onChange: {
                self.changes += 1
            }
        }
    }
}

@Suite("Live updates loop", .serialized)
@MainActor
struct LiveUpdatesTests {

    private func eventually(_ seconds: Double = 5, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    @Test("each change reloads the screen")
    func eventCallsOnChange() async {
        let h = Harness()
        let task = h.start()
        defer { task.cancel() }
        #expect(await eventually { h.continuations.count == 1 })
        #expect(h.changes == 0, "the first subscribe must not reload: the screen just loaded")
        h.continuations[0].yield()
        h.continuations[0].yield()
        #expect(await eventually { h.changes == 2 })
    }

    /// LIVE-02: the app opened offline. Before, the screen gave up after one try.
    @Test("a failed subscribe is retried until it succeeds")
    func failureIsRetried() async {
        let h = Harness()
        h.failuresRemaining = 3
        let task = h.start()
        defer { task.cancel() }
        #expect(await eventually { h.continuations.count == 1 })
        #expect(h.attempts == 4)
        #expect(h.changes == 0, "nothing was missed: there was no earlier subscription")
    }

    /// Supabase does not replay events sent while the channel was down, so coming back must reload.
    @Test("a closed channel re-subscribes and reloads once")
    func closedChannelResubscribesAndReloads() async {
        let h = Harness()
        let task = h.start()
        defer { task.cancel() }
        #expect(await eventually { h.continuations.count == 1 })
        h.continuations[0].finish()
        #expect(await eventually { h.continuations.count == 2 })
        #expect(await eventually { h.changes == 1 })
    }

    /// The view's task is cancelled when the screen goes away; the loop must stop subscribing.
    @Test("cancelling the task stops the loop")
    func cancellationStops() async {
        let h = Harness()
        h.failuresRemaining = 1_000
        let task = h.start()
        #expect(await eventually { h.attempts >= 2 })
        task.cancel()
        await task.value
        let after = h.attempts
        try? await Task.sleep(for: .milliseconds(100))
        #expect(h.attempts == after)
    }

    @Test("each screen watches only its own rows")
    func watchesAreScoped() {
        let g = UUID(), u = UUID()
        #expect(LiveUpdates.groupDetail(groupID: g).map(\.table) == ["expenses", "settlements", "group_members", "groups"])
        #expect(LiveUpdates.friends(userID: u).map(\.table) == ["friends", "friends", "ious", "ious"])
        #expect(LiveUpdates.activity(userID: u).map(\.table) == ["notifications"])
        #expect(LiveUpdates.groupDetail(groupID: g).allSatisfy { $0.value == g })
        #expect(LiveUpdates.friends(userID: u).map(\.column) == ["requester_id", "addressee_id", "lender_id", "borrower_id"])
        #expect((LiveUpdates.friends(userID: u) + LiveUpdates.activity(userID: u)).allSatisfy { $0.value == u })
        #expect(LiveUpdates.activity(userID: u).first?.column == "recipient_id")
    }
}
