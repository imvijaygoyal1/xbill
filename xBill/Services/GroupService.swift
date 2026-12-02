//
//  GroupService.swift
//  xBill
//
//  Copyright © 2026 Vijay Goyal. All rights reserved.
//

import Foundation
import Supabase

// MARK: - GroupService

@MainActor
final class GroupService {
    static let shared = GroupService()
    private let supabase = SupabaseManager.shared
    private init() {}

    // MARK: - Fetch

    func fetchGroups(for userID: UUID) async throws -> [BillGroup] {
        let groupIDs = try await memberGroupIDs(userID: userID)
        guard !groupIDs.isEmpty else { return [] }
        return try await supabase.table("groups")
            .select()
            .in("id", values: groupIDs)
            .eq("is_archived", value: false)
            .execute()
            .value
    }

    func fetchArchivedGroups(for userID: UUID) async throws -> [BillGroup] {
        let groupIDs = try await memberGroupIDs(userID: userID)
        guard !groupIDs.isEmpty else { return [] }
        return try await supabase.table("groups")
            .select()
            .in("id", values: groupIDs)
            .eq("is_archived", value: true)
            .execute()
            .value
    }

    private func memberGroupIDs(userID: UUID) async throws -> [UUID] {
        struct Row: Decodable {
            let groupId: UUID
            enum CodingKeys: String, CodingKey { case groupId = "group_id" }
        }
        let rows: [Row] = try await supabase.table("group_members")
            .select("group_id")
            .eq("user_id", value: userID)
            .eq("is_active", value: true)
            .execute()
            .value
        return rows.map(\.groupId)
    }

    func fetchGroup(id: UUID) async throws -> BillGroup {
        try await supabase.table("groups")
            .select()
            .eq("id", value: id)
            .single()
            .execute()
            .value
    }

    func fetchMembers(groupID: UUID, includeInactive: Bool = false) async throws -> [User] {
        struct Row: Decodable {
            let userId: UUID
            let isActive: Bool
            let displayNameSnapshot: String?
            let avatarURLSnapshot: String?
            let joinedAt: Date

            enum CodingKeys: String, CodingKey {
                case userId = "user_id"
                case isActive = "is_active"
                case displayNameSnapshot = "display_name_snapshot"
                case avatarURLSnapshot = "avatar_url_snapshot"
                case joinedAt = "joined_at"
            }
        }
        var query = supabase.table("group_members")
            .select("user_id,is_active,display_name_snapshot,avatar_url_snapshot,joined_at")
            .eq("group_id", value: groupID)
        if !includeInactive {
            query = query.eq("is_active", value: true)
        }
        let rows: [Row] = try await query.execute().value
        let ids = rows.map(\.userId)
        guard !ids.isEmpty else { return [] }
        let profiles: [User] = try await supabase.table("profiles")
            .select()
            .in("id", values: ids)
            .execute()
            .value
        let profileMap = Dictionary(uniqueKeysWithValues: profiles.map { ($0.id, $0) })

        return rows.map { row in
            if var profile = profileMap[row.userId] {
                profile.isActive = row.isActive
                return profile
            }
            return User(
                id: row.userId,
                email: "",
                displayName: row.displayNameSnapshot ?? "Deleted User",
                avatarURL: row.avatarURLSnapshot.flatMap { URL(string: $0) },
                isActive: row.isActive,
                createdAt: row.joinedAt
            )
        }
    }

    // MARK: - Home balances

    /// `public.get_group_balances()` — one row per (group, member) for the caller's active,
    /// non-archived groups, carrying the member's profile and their net balance there.
    ///
    /// Takes no parameters on purpose: the function keys on `auth.uid()`, so there is no argument
    /// that could ask for somebody else's groups. It is `SECURITY INVOKER`, so RLS still decides
    /// what the caller may read.
    func groupBalances() async throws -> [GroupBalanceRow] {
        try await supabase.client
            .rpc("get_group_balances")
            .execute()
            .value
    }

    // MARK: - Create

    func createGroup(name: String, emoji: String, currency: String, createdBy: UUID) async throws -> BillGroup {
        struct Params: Encodable {
            let p_name: String
            let p_emoji: String
            let p_currency: String
        }
        // H-07: atomic RPC — group INSERT + member INSERT in one transaction.
        // Eliminates the window where the group exists but the creator is not a member.
        let groups: [BillGroup] = try await supabase.client
            .rpc("create_group_with_member", params: Params(p_name: name, p_emoji: emoji, p_currency: currency))
            .execute()
            .value
        guard let group = groups.first else {
            throw AppError.serverError("create_group_with_member returned no rows")
        }
        return group
    }

    // MARK: - Update

    func updateGroup(_ group: BillGroup) async throws -> BillGroup {
        struct Payload: Encodable {
            let name: String
            let emoji: String
            let currency: String
            let isArchived: Bool
            enum CodingKeys: String, CodingKey {
                case name, emoji, currency
                case isArchived = "is_archived"
            }
        }
        return try await supabase.table("groups")
            .update(Payload(name: group.name, emoji: group.emoji, currency: group.currency, isArchived: group.isArchived))
            .eq("id", value: group.id)
            .select()
            .single()
            .execute()
            .value
    }

    // MARK: - Members

    func addMember(groupId: UUID, userId: UUID) async throws {
        struct Payload: Encodable {
            let groupId: UUID
            let userId: UUID
            enum CodingKeys: String, CodingKey {
                case groupId = "p_group_id"
                case userId  = "p_user_id"
            }
        }
        try await supabase.client.rpc("add_or_reactivate_group_member", params: Payload(groupId: groupId, userId: userId))
            .execute()
    }

    func removeMember(groupId: UUID, userId: UUID) async throws {
        struct Deleted: Decodable {
            let userId: UUID
            enum CodingKeys: String, CodingKey { case userId = "user_id" }
        }
        let rows: [Deleted] = try await supabase.client.rpc(
            "deactivate_group_member",
            params: DeactivateGroupMemberParams(groupId: groupId, userId: userId)
        )
            .execute()
            .value
        guard !rows.isEmpty else {
            throw AppError.unknown("Only the group creator can remove other members.")
        }
    }

    // MARK: - Delete

    func deleteGroup(groupId: UUID) async throws {
        let rows: [AffectedRowID] = try await supabase.table("groups")
            .delete()
            .eq("id", value: groupId)
            .select("id")
            .execute()
            .value
        try SupabaseWrite.requireAffected(rows, table: "groups", id: groupId)
    }

    // MARK: - Invites

    /// Emails an invite that the recipient can actually act on.
    ///
    /// INV-03: this used to send only the group's name and the recipients' addresses. The
    /// `invite-member` function builds a join link **only when `joinToken` is present**, so every
    /// invite email ever sent fell to its fallback branch — a "Download xBill" link and nothing to
    /// join with. Its copy then told the recipient to "sign in with this email address to join the
    /// group", which nothing in the system does.
    ///
    /// One token serves the whole batch: tokens are reusable until they expire (INV-02), so a
    /// group invited five people at once shares one link rather than minting five.
    func inviteMembers(
        emails: [String],
        groupID: UUID,
        groupName: String,
        groupEmoji: String,
        inviterName: String,
        createdBy: UUID
    ) async throws {
        let invite = try await reusableOrNewInvite(groupID: groupID, createdBy: createdBy)
        struct InvitePayload: Encodable {
            let groupName: String
            let groupEmoji: String
            let inviterName: String
            let emails: [String]
            let joinToken: String
            enum CodingKeys: String, CodingKey {
                case groupName   = "groupName"
                case groupEmoji  = "groupEmoji"
                case inviterName = "inviterName"
                case emails
                case joinToken   = "joinToken"
            }
        }
        struct InviteResponse: Decodable {
            let sent: Int
            let failed: [String]
        }
        let payload = InvitePayload(
            groupName: groupName,
            groupEmoji: groupEmoji,
            inviterName: inviterName,
            emails: emails,
            joinToken: invite.token
        )
        let _: InviteResponse = try await supabase.client.functions
            .invoke("invite-member", options: .init(body: payload))
    }

    // MARK: - Invite Links

    /// INV-12: an invite link lives 7 days and is multi-use (INV-02), so opening the invite screen
    /// or emailing someone should hand out the link already live instead of minting another. Before
    /// this every visit to the invite screen created a new row, and one group held four live links.
    ///
    /// Reuses a link only while it has at least a day left, so nobody is handed a link that dies
    /// before they get round to tapping it. Any lookup failure falls through to creating one: a
    /// spare row costs nothing, a missing invite blocks the person inviting.
    func reusableOrNewInvite(groupID: UUID, createdBy: UUID) async throws -> GroupInvite {
        let live: [GroupInvite] = (try? await supabase.table("group_invites")
            .select()
            .eq("group_id", value: groupID)
            .order("expires_at", ascending: false)
            .limit(5)
            .execute()
            .value) ?? []
        if let reusable = Self.reusableInvite(from: live, now: Date()) { return reusable }
        return try await createInvite(groupID: groupID, createdBy: createdBy)
    }

    /// The invite with the most time left, if it has at least a day. Pure, so both edges are tested.
    nonisolated static func reusableInvite(from invites: [GroupInvite], now: Date) -> GroupInvite? {
        invites
            .filter { $0.expiresAt > now.addingTimeInterval(24 * 60 * 60) }
            .max { $0.expiresAt < $1.expiresAt }
    }

    func createInvite(groupID: UUID, createdBy: UUID) async throws -> GroupInvite {
        struct Payload: Encodable {
            let groupID: UUID
            let createdBy: UUID
            enum CodingKeys: String, CodingKey {
                case groupID   = "group_id"
                case createdBy = "created_by"
            }
        }
        return try await supabase.table("group_invites")
            .insert(Payload(groupID: groupID, createdBy: createdBy))
            .select()
            .single()
            .execute()
            .value
    }

    // `fetchInvite(token:)` was REMOVED (INV-01). It selected `group_invites` directly, which RLS
    // restricts to a group's creator or its existing members — so it could never succeed for the
    // one caller that needed it, an invitee. Use `fetchInvitePreview(token:)`. Do not reinstate a
    // direct select here; the same policy will silently return zero rows again.

    /// What the join screen needs to show, fetched WITHOUT reading `group_invites` or `groups`.
    ///
    /// INV-01: both of those tables are RLS-restricted to a group's creator or its existing
    /// members, and an invitee is neither — which is the entire point of an invite. Selecting
    /// them directly returned zero rows and rendered "Invalid Invite" before the user could press
    /// Join. Possession of the token is the capability; `get_invite_preview` is SECURITY DEFINER
    /// and returns only the group's public face.
    func fetchInvitePreview(token: String) async throws -> InvitePreview {
        struct Params: Encodable { let p_token: String }
        let rows: [InvitePreview] = try await supabase.client
            .rpc("get_invite_preview", params: Params(p_token: token))
            .execute()
            .value
        guard let preview = rows.first else {
            throw AppError.validationFailed("This invite link is invalid or has expired.")
        }
        return preview
    }

    /// Validates the token and adds the current user to the group atomically (SECURITY DEFINER RPC).
    /// Returns the joined group_id on success.
    func joinGroupViaInvite(token: String) async throws -> UUID {
        struct Params: Encodable { let p_token: String }
        return try await supabase.client.rpc("join_group_via_invite", params: Params(p_token: token))
            .execute()
            .value
    }

    // MARK: - Profile Lookup

    /// Returns xBill profiles matching any of the provided email addresses.
    /// Uses a SECURITY DEFINER RPC so callers cannot enumerate the profiles table directly.
    func lookupProfilesByEmail(_ emails: [String]) async throws -> [User] {
        struct Params: Encodable { let p_emails: [String] }
        struct Row: Decodable {
            let id: UUID
            let email: String?
            let displayName: String
            let avatarURL: String?
            enum CodingKeys: String, CodingKey {
                case id
                case email
                case displayName = "display_name"
                case avatarURL   = "avatar_url"
            }
        }
        let rows: [Row] = try await supabase.client
            .rpc("lookup_profiles_by_email", params: Params(p_emails: emails))
            .execute()
            .value
        return rows.map { User(id: $0.id, email: $0.email ?? "", displayName: $0.displayName,
                               avatarURL: $0.avatarURL.flatMap { URL(string: $0) },
                               // createdAt synthesised — not the actual registration date; do not sort by this field.
                               createdAt: Date()) }
    }

    // MARK: - Realtime

    /// The realtime topic for one Home subscription: scoped to the user and unique per call.
    ///
    /// LIVE-01: unique because Home now rebuilds its channel when the group set changes, and the
    /// SDK's `removeChannel` clears its cache **by topic** — and disconnects the socket when that
    /// leaves no channels. With a shared topic, the old stream's asynchronous cleanup could run
    /// after the new channel subscribed and remove it.
    nonisolated static func realtimeTopic(for userID: UUID) -> String {
        "groups-\(userID.uuidString)-\(UUID().uuidString.prefix(8))"
    }

    /// Yields whenever anything Home's numbers are built from changes for this user: their
    /// memberships, the groups' metadata, and (LIVE-01) the expenses, settlements and IOUs inside
    /// them.
    ///
    /// The filters are fixed at subscribe time, so the caller must re-subscribe when the group set
    /// changes (`HomeViewModel.resubscribeIfGroupsChanged`). Expenses, settlements and IOUs need
    /// migration 061 (publication + `REPLICA IDENTITY FULL`, without which a filtered DELETE is
    /// never delivered). IOUs belong to no group, so they are matched on the user's two roles.
    func groupChanges(userID: UUID, groupIDs: [UUID]) async throws -> AsyncStream<Void> {
        let channel = supabase.client.channel(Self.realtimeTopic(for: userID))
        // An empty `in` filter is not a valid filter; the nil UUID matches nothing.
        let ids = groupIDs.isEmpty ? [UUID(uuidString: "00000000-0000-0000-0000-000000000000")!] : groupIDs
        let streams: [AsyncStream<AnyAction>] = [
            channel.postgresChange(AnyAction.self, schema: "public", table: "group_members",
                                   filter: .eq("user_id", value: userID)),
            channel.postgresChange(AnyAction.self, schema: "public", table: "groups",
                                   filter: .in("id", values: ids)),
            channel.postgresChange(AnyAction.self, schema: "public", table: "expenses",
                                   filter: .in("group_id", values: ids)),
            channel.postgresChange(AnyAction.self, schema: "public", table: "settlements",
                                   filter: .in("group_id", values: ids)),
            channel.postgresChange(AnyAction.self, schema: "public", table: "ious",
                                   filter: .eq("lender_id", value: userID)),
            channel.postgresChange(AnyAction.self, schema: "public", table: "ious",
                                   filter: .eq("borrower_id", value: userID)),
        ]
        try await channel.subscribeWithError()
        let client = supabase.client
        return AsyncStream { continuation in
            // M-17: retain task handles so they can be cancelled when the stream terminates.
            // Without retention the tasks are fire-and-forget and keep running even after
            // the consumer (HomeViewModel) cancels the enclosing Task.
            let tasks = streams.map { stream in
                Task { for await _ in stream { continuation.yield() } }
            }
            continuation.onTermination = { _ in
                tasks.forEach { $0.cancel() }
                Task { await client.removeChannel(channel) }
            }
        }
    }
}

// Keep Sendable protocol conformances in the same file as the concrete type for Swift 6.
extension GroupService: GroupDataProviding {}
extension GroupService: HomeGroupDataProviding {}

private struct DeactivateGroupMemberParams: Encodable {
    let groupId: UUID
    let userId: UUID

    enum CodingKeys: String, CodingKey {
        case groupId = "p_group_id"
        case userId = "p_user_id"
    }
}
