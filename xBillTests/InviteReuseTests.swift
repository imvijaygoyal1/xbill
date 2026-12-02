//
//  InviteReuseTests.swift
//  xBillTests
//
//  INV-12. The invite screen minted a new link on every visit. It now reuses the live one, but only
//  while that link has at least a day left.
//

import Foundation
import Testing
@testable import xBill

@Suite("Invite reuse")
struct InviteReuseTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func invite(_ token: String, expiresIn hours: Double) -> GroupInvite {
        GroupInvite(token: token, groupID: UUID(), createdBy: UUID(),
                    expiresAt: now.addingTimeInterval(hours * 3600))
    }

    @Test("no invites: nothing to reuse")
    func empty() {
        #expect(GroupService.reusableInvite(from: [], now: now) == nil)
    }

    @Test("the link with the most time left is reused")
    func picksLongestLived() {
        let pick = GroupService.reusableInvite(
            from: [invite("a", expiresIn: 30), invite("b", expiresIn: 150), invite("c", expiresIn: 90)], now: now)
        #expect(pick?.token == "b")
    }

    /// A link that dies before the person gets round to tapping it is worse than a new one.
    @Test("a link with under a day left is not handed out")
    func nearlyExpiredIsSkipped() {
        #expect(GroupService.reusableInvite(from: [invite("a", expiresIn: 23.9)], now: now) == nil)
        #expect(GroupService.reusableInvite(from: [invite("a", expiresIn: -5)], now: now) == nil)
        #expect(GroupService.reusableInvite(from: [invite("a", expiresIn: 24.1)], now: now)?.token == "a")
    }
}
