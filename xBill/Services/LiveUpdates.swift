//
//  LiveUpdates.swift
//  xBill
//
//  Copyright © 2026 Vijay Goyal. All rights reserved.
//

import Foundation
import Supabase

/// LIVE-03: one way for a screen to hear that rows it shows changed somewhere else.
///
/// Home has its own loop (`HomeViewModel.startRealtimeUpdates`) because it also rebuilds the
/// channel when the group list changes. The group screen, Friends and Activity only need
/// "something I show changed, reload", so they share this.
///
/// Usage, from a view: `.task(id: …) { await LiveUpdates.run(label:subscribe:onChange:) }`.
/// SwiftUI cancels the task when the view goes away, which ends the loop and removes the channel.
enum LiveUpdates {

    /// One table to watch, limited to rows where `column` equals `value`. Every watch carries a
    /// filter by construction: an unfiltered watch would ask for every user's rows.
    struct Watch: Equatable, Sendable {
        let table: String
        let column: String
        let value: UUID
        var filter: RealtimePostgresFilter { .eq(column, value: value) }
    }

    /// Subscribes one channel to every `Watch` and yields once per change on any of them.
    ///
    /// The topic is unique per call (LIVE-01c): `removeChannel` works by topic, so two screens
    /// sharing one would tear each other down.
    @MainActor
    static func changes(topicPrefix: String, watching: [Watch]) async throws -> AsyncStream<Void> {
        let client = SupabaseManager.shared.client
        let channel = client.channel("\(topicPrefix)-\(UUID().uuidString.prefix(8))")
        let streams: [AsyncStream<AnyAction>] = watching.map {
            channel.postgresChange(AnyAction.self, schema: "public", table: $0.table, filter: $0.filter)
        }
        try await channel.subscribeWithError()
        return AsyncStream { continuation in
            let tasks = streams.map { stream in
                Task { for await _ in stream { continuation.yield() } }
            }
            continuation.onTermination = { _ in
                tasks.forEach { $0.cancel() }
                Task { await client.removeChannel(channel) }
            }
        }
    }

    /// Keeps a screen subscribed until the calling task is cancelled.
    ///
    /// - A failed subscribe (offline, refused) waits and tries again instead of giving up
    ///   (LIVE-02). Waits come from `retryDelay`, growing and capped.
    /// - Every event calls `onChange`.
    /// - A re-subscribe after a failure or a closed channel also calls `onChange` once, because
    ///   Supabase does not replay what was sent while nobody was listening.
    @MainActor
    static func run(
        label: String,
        retryDelay: (Int) -> Duration = { HomeViewModel.defaultRealtimeRetryDelay(attempt: $0) },
        subscribe: () async throws -> AsyncStream<Void>,
        onChange: () async -> Void
    ) async {
        var failures = 0
        var hasSubscribedBefore = false
        while !Task.isCancelled {
            let stream: AsyncStream<Void>
            do {
                stream = try await subscribe()
            } catch {
                failures += 1
                AppDiagnostics.log(.sync, "LiveUpdates.subscribeFailed", [
                    ("screen", label), ("attempt", failures), ("error", AppDiagnostics.describe(error))
                ])
                try? await Task.sleep(for: retryDelay(failures))
                continue
            }
            guard !Task.isCancelled else { return }
            AppDiagnostics.log(.sync, "LiveUpdates.subscribed", [
                ("screen", label), ("resubscribe", hasSubscribedBefore)
            ])
            if hasSubscribedBefore { await onChange() }
            hasSubscribedBefore = true
            for await _ in stream {
                guard !Task.isCancelled else { return }
                failures = 0
                AppDiagnostics.log(.sync, "LiveUpdates.event", [("screen", label)])
                await onChange()
            }
            guard !Task.isCancelled else { return }
            failures += 1
            AppDiagnostics.log(.sync, "LiveUpdates.closed", [("screen", label), ("attempt", failures)])
            try? await Task.sleep(for: retryDelay(failures))
        }
    }

    // MARK: - What each screen watches

    /// The group screen: its expenses, payments, members, and the group row itself.
    static func groupDetail(groupID: UUID) -> [Watch] {
        [
            Watch(table: "expenses", column: "group_id", value: groupID),
            Watch(table: "settlements", column: "group_id", value: groupID),
            Watch(table: "group_members", column: "group_id", value: groupID),
            Watch(table: "groups", column: "id", value: groupID),
        ]
    }

    /// Friends: requests and friendships in either direction, and IOUs either way (migration 063
    /// publishes `friends`; 061 published `ious`).
    static func friends(userID: UUID) -> [Watch] {
        [
            Watch(table: "friends", column: "requester_id", value: userID),
            Watch(table: "friends", column: "addressee_id", value: userID),
            Watch(table: "ious", column: "lender_id", value: userID),
            Watch(table: "ious", column: "borrower_id", value: userID),
        ]
    }

    /// Activity: notifications addressed to this person (migration 063).
    static func activity(userID: UUID) -> [Watch] {
        [Watch(table: "notifications", column: "recipient_id", value: userID)]
    }
}
