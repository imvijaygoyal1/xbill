//
//  GroupViewModelStateTests.swift
//  xBillTests
//
//  Copyright © 2026 Vijay Goyal. All rights reserved.
//
//  Senior review of 2026-07-28, REV-02 … REV-05. Every one of these paths went through a
//  `.shared` singleton, so none of them could be exercised before `GroupDataProviding` /
//  `ExpenseDataProviding` were introduced.
//

import Foundation
import Testing
@testable import xBill

/// Pinned identity — see `coverageUserID` in `ViewModelCoverageTests.swift` for why the default
/// (`AuthService.shared.currentUserID`) must never be relied on from a test.
private let stateTestUserID = UUID()


/// A fetch timeout long enough that it cannot fire, for tests whose fakes return instantly.
///
/// **FLAKE-04.** `GroupViewModel` defaults to `.seconds(12)`, and `withTimeout` races the operation
/// against `Task.sleep`. The fakes are `@MainActor`; the sleep is not. Starving the MainActor for
/// twelve seconds under full-suite load made a fake that never touched the network "time out",
/// leaving `splitsMap` empty and the balance at zero — wearing the exact error text of FLAKE-02,
/// which is a different bug entirely. Two tests ran for **48 seconds** (a multiple of 12) while
/// their own siblings ran in 32 ms.
///
/// A timeout is a production concern. These tests say "not this run" — the same move as
/// `isConnectedProvider` and `currentUserIDProvider`, and for the same reason: a dependency on the
/// host that no fake can override. Use it at every `GroupViewModel` construction that calls
/// `load()`; a test that actually wants to exercise the timeout passes its own short duration, and
/// `withTimeout` itself is covered directly in `ViewModelCoverageTests`.
let testFetchTimeout: Duration = .seconds(3600)

// MARK: - Fakes

@MainActor
final class FakeExpenseService: ExpenseDataProviding {
    var expenses: [Expense] = []
    var splits: [Split] = []
    var deletedExpenseIDs: [UUID] = []
    var fetchSplitsError: Error?
    var notifyCount = 0
    /// Counts split fetches so a test can assert that recording or deleting a payment performs
    /// none. A fetch is a suspension point, and a suspension between the two mutations a
    /// payment makes is what crashed `UICollectionView` on device — see `applyDerivedBalances`.
    var fetchSplitsCount = 0

    func fetchExpenses(groupID: UUID, limit: Int?) async throws -> [Expense] { expenses }

    func fetchSplits(expenseIDs: [UUID]) async throws -> [Split] {
        fetchSplitsCount += 1
        if let fetchSplitsError { throw fetchSplitsError }
        return splits.filter { expenseIDs.contains($0.expenseID) }
    }

    func deleteExpense(id: UUID) async throws {
        deletedExpenseIDs.append(id)
        expenses.removeAll { $0.id == id }
    }

    // MARK: Recurring-expense seam
    var dueRecurring: [Expense] = []
    var dueRecurringError: Error?
    /// Template ids whose instantiation was *attempted*, in order. CRIT-01 was that one failure
    /// aborted the whole batch, so which ids are reached is the assertion that matters.
    var recurringAttempts: [(templateID: UUID, expected: Date, newNext: Date)] = []
    /// Template ids that should throw when instantiated.
    var recurringFailures: Set<UUID> = []

    func fetchDueRecurringExpenses(groupID: UUID) async throws -> [Expense] {
        if let dueRecurringError { throw dueRecurringError }
        return dueRecurring
    }

    func createRecurringInstance(templateID: UUID, expectedNextOccurrence: Date, newNextOccurrence: Date) async throws -> Expense? {
        recurringAttempts.append((templateID, expectedNextOccurrence, newNextOccurrence))
        if recurringFailures.contains(templateID) {
            throw AppError.serverError("instantiation refused")
        }
        return nil
    }
    func notifySettlementRecorded(settlementID: UUID) async {
        notifyCount += 1
    }
}

@MainActor
final class FakeGroupService: GroupDataProviding {
    var members: [User] = []
    var groups: [BillGroup] = []
    func fetchGroups(for userID: UUID) async throws -> [BillGroup] { groups }
    func fetchMembers(groupID: UUID, includeInactive: Bool) async throws -> [User] { members }
    func addMember(groupId: UUID, userId: UUID) async throws {}
    func removeMember(groupId: UUID, userId: UUID) async throws {}
    var updateGroupError: Error?
    private(set) var updatedGroups: [BillGroup] = []
    func updateGroup(_ group: BillGroup) async throws -> BillGroup {
        if let updateGroupError { throw updateGroupError }
        updatedGroups.append(group)
        return group
    }
}

// MARK: - Fixtures

@MainActor
private func makeGroup() -> BillGroup {
    BillGroup(id: UUID(), name: "Trip", emoji: "✈️", createdBy: UUID(), isArchived: false, currency: "USD", createdAt: Date())
}

@MainActor
private func makeExpense(id: UUID = UUID(), payerID: UUID, groupID: UUID, amount: Decimal = 30) -> Expense {
    Expense(
        id: id, groupID: groupID, title: "Dinner", amount: amount, currency: "USD",
        payerID: payerID, category: .food, notes: nil, receiptURL: nil,
        originalAmount: nil, originalCurrency: nil, recurrence: .none,
        nextOccurrenceDate: nil, createdAt: Date()
    )
}

@MainActor
private func makeSplit(expenseID: UUID, userID: UUID, amount: Decimal) -> Split {
    Split(id: UUID(), expenseID: expenseID, userID: userID, amount: amount)
}

// MARK: - REV-03

@Suite("Deleted expense does not resurrect", .serialized)
@MainActor
struct DeletedExpenseTests {

    /// REV-03. `applyFetchedExpenses` re-merges any `locallyCreatedExpenses` entry missing
    /// from a fetch, and only clears an entry when it *appears* in a fetch. `deleteExpense`
    /// never removed it, so a just-deleted expense came back on the next load and stayed
    /// back for the life of the view model.
    @Test("An expense created then deleted locally does not come back on reload")
    func deletedLocalExpenseStaysDeleted() async {
        let group = makeGroup()
        let expenseService = FakeExpenseService()
        let groupService = FakeGroupService()
        let vm = GroupViewModel(group: group, groupService: groupService, expenseService: expenseService,
                                settlementService: FakeSettlementService(),
                                currentUserIDProvider: { stateTestUserID },
                                isConnectedProvider: { true },
                                fetchTimeout: testFetchTimeout)

        let expense = makeExpense(payerID: UUID(), groupID: group.id)
        vm.recordCreatedExpense(expense)
        #expect(vm.expenses.contains { $0.id == expense.id })

        await vm.deleteExpense(expense)
        #expect(!vm.expenses.contains { $0.id == expense.id })

        // The server never knew about it, so the reload returns nothing.
        await vm.load(showError: false)

        #expect(!vm.expenses.contains { $0.id == expense.id })
    }
}

// MARK: - REV-04

@Suite("Stale-data flag survives the balance recompute", .serialized)
@MainActor
struct BalanceLoadFailedFlagTests {

    /// REV-04. `applyFetchedExpenses` raises `balanceLoadFailed` when a reload returns an
    /// empty list for a group known to have expenses. `load()` then called `computeBalances`,
    /// which cleared the flag before any view could read it — so the refresh state never
    /// rendered.
    @Test("An empty reload for a known non-empty group leaves the stale flag set")
    func emptyReloadKeepsFlag() async {
        let group = makeGroup()
        let expenseService = FakeExpenseService()
        let groupService = FakeGroupService()
        let vm = GroupViewModel(group: group, groupService: groupService, expenseService: expenseService,
                                settlementService: FakeSettlementService(),
                                currentUserIDProvider: { stateTestUserID },
                                isConnectedProvider: { true },
                                fetchTimeout: testFetchTimeout)

        vm.expenses = [makeExpense(payerID: UUID(), groupID: group.id)]
        vm.hasKnownNonEmptyExpenses = true
        expenseService.expenses = []   // server returns nothing

        await vm.load(showError: false)

        #expect(vm.balanceLoadFailed)
        #expect(!vm.expenses.isEmpty)   // previous expenses are kept
    }

    /// LIVE-04. Another member deleted the group's last expense. The same load lists the caller
    /// as an active member, so the server could see the group and the empty list is the truth.
    /// Before, the guard above kept the deleted row forever, and the cache brought it back on relaunch.
    @Test("An empty reload is believed when the same load lists me as an active member")
    func confirmedEmptyReloadClears() async {
        let group = makeGroup()
        let expenseService = FakeExpenseService()
        let groupService = FakeGroupService()
        groupService.members = [User(id: stateTestUserID, email: "me@example.com", displayName: "Me",
                                     avatarURL: nil, createdAt: Date())]
        let vm = GroupViewModel(group: group, groupService: groupService, expenseService: expenseService,
                                settlementService: FakeSettlementService(),
                                currentUserIDProvider: { stateTestUserID },
                                isConnectedProvider: { true },
                                fetchTimeout: testFetchTimeout)
        vm.expenses = [makeExpense(payerID: UUID(), groupID: group.id)]
        vm.hasKnownNonEmptyExpenses = true
        expenseService.expenses = []

        await vm.load(showError: false)

        #expect(vm.expenses.isEmpty)
        #expect(!vm.balanceLoadFailed)
    }

    /// The guard must still hold when the member list cannot vouch for the read: a removed member
    /// (inactive) or someone else's row proves nothing about this session.
    @Test("an inactive or absent membership does not confirm an empty reload")
    func unconfirmedMembershipKeepsGuard() {
        let me = UUID()
        let mine = User(id: me, email: "m@x", displayName: "M", avatarURL: nil, createdAt: Date())
        let gone = User(id: me, email: "m@x", displayName: "M", avatarURL: nil, isActive: false, createdAt: Date())
        let other = User(id: UUID(), email: "o@x", displayName: "O", avatarURL: nil, createdAt: Date())
        #expect(GroupViewModel.readCanSeeGroup([mine, other], currentUserID: me))
        #expect(!GroupViewModel.readCanSeeGroup([gone, other], currentUserID: me))
        #expect(!GroupViewModel.readCanSeeGroup([other], currentUserID: me))
        #expect(!GroupViewModel.readCanSeeGroup([], currentUserID: me))
        #expect(!GroupViewModel.readCanSeeGroup([mine], currentUserID: nil))
    }

    @Test("A healthy reload clears the stale flag")
    func healthyReloadClearsFlag() async {
        let group = makeGroup()
        let expenseService = FakeExpenseService()
        let vm = GroupViewModel(group: group, groupService: FakeGroupService(), expenseService: expenseService,
                                settlementService: FakeSettlementService(),
                                currentUserIDProvider: { stateTestUserID },
                                isConnectedProvider: { true },
                                fetchTimeout: testFetchTimeout)

        expenseService.expenses = [makeExpense(payerID: UUID(), groupID: group.id)]
        vm.balanceLoadFailed = true

        await vm.load(showError: false)

        #expect(!vm.balanceLoadFailed)
    }
}

/// Applying a saved expense must not hit the network. The edit has ALREADY been written by
/// `update_expense_with_splits`; a second write was both a wasted round-trip and — once the
/// concurrency token existed — a way to put a stale token back into the row.
///
/// Mirrors the payment tests, which assert a fetch count for the same reason.
@Suite("Applying a saved expense")
@MainActor
struct ApplySavedExpenseTests {

    @Test("Replaces the row in place rather than appending")
    func replacesTheRowInPlace() async {
        let group = makeGroup()
        let fake = FakeExpenseService()
        let vm = GroupViewModel(group: group, groupService: FakeGroupService(),
                                expenseService: fake, settlementService: FakeSettlementService(),
                                currentUserIDProvider: { stateTestUserID },
                                isConnectedProvider: { true },
                                fetchTimeout: testFetchTimeout)

        let original = makeExpense(payerID: UUID(), groupID: group.id, amount: Decimal(string: "100.00")!)
        vm.expenses = [original]

        var saved = original
        saved.title  = "Dinner (team)"
        saved.amount = Decimal(string: "120.00")!

        await vm.applySavedExpense(saved)

        #expect(vm.expenses.count == 1)
        #expect(vm.expenses[0].title == "Dinner (team)")
        #expect(vm.expenses[0].amount == Decimal(string: "120.00")!)
    }

    /// **This must NOT be "optimised" into a zero-fetch apply.**
    ///
    /// The payment paths assert a fetch count of zero, and copying that here is wrong in a way
    /// that is invisible until someone's balance is off. `update_expense_with_splits` DELETEs and
    /// re-INSERTs the expense's splits, so `splitsMap` is stale the instant an edit lands;
    /// recomputing from it would show the new amount against the old shares — SPLIT-02 exactly,
    /// the defect this whole feature is built on top of.
    ///
    /// A settlement is the opposite case: it cannot change a split, so its fetch is pure cost and
    /// the suspension it introduces is what crashed `UICollectionView` on device (DEV-03).
    ///
    /// A read is also harmless to the concurrency guard. What had to go was the second *write*,
    /// which sent the client's stale `updated_at` back into the row — and that is now structural:
    /// `ExpenseDataProviding` has no expense-write method left to call.
    @Test("Recomputes balances from freshly fetched splits, not the stale map")
    func recomputesFromFreshSplits() async {
        let group = makeGroup()
        let fake = FakeExpenseService()
        let vm = GroupViewModel(group: group, groupService: FakeGroupService(),
                                expenseService: fake, settlementService: FakeSettlementService(),
                                currentUserIDProvider: { stateTestUserID },
                                isConnectedProvider: { true },
                                fetchTimeout: testFetchTimeout)

        let original = makeExpense(payerID: UUID(), groupID: group.id, amount: Decimal(string: "100.00")!)
        vm.expenses = [original]

        var saved = original
        saved.amount = Decimal(string: "120.00")!

        let before = fake.fetchSplitsCount
        await vm.applySavedExpense(saved)

        #expect(fake.fetchSplitsCount > before,
                "balances must be recomputed from re-read splits — the RPC replaced them")
    }

    @Test("An unknown expense is ignored rather than appended")
    func unknownExpenseIsIgnored() async {
        let group = makeGroup()
        let vm = GroupViewModel(group: group, groupService: FakeGroupService(),
                                expenseService: FakeExpenseService(),
                                settlementService: FakeSettlementService(),
                                currentUserIDProvider: { stateTestUserID },
                                isConnectedProvider: { true },
                                fetchTimeout: testFetchTimeout)
        vm.expenses = []

        let stranger = makeExpense(payerID: UUID(), groupID: group.id, amount: Decimal(string: "1.00")!)
        await vm.applySavedExpense(stranger)

        #expect(vm.expenses.isEmpty)
    }
}

// MARK: - Which source load() reads

/// The discriminator that identified the 2026-09-10 payment-suite flake, kept executable.
///
/// `isConnectedProvider` defaults to the real `NWPathMonitor` singleton, so a test that omits it
/// is at the mercy of the host's network path. The failure is silent: no throw, no error alert,
/// and `balanceLoadFailed` deliberately stays false, so the *only* difference between "we went
/// offline and the cache was empty" and "the split maths is broken" is a zero balance. These two
/// tests pin both sides of that fork, so the next person who sees a bare zero can tell which one
/// they are looking at instead of re-deriving it.
@Suite("Connectivity decides which source load() reads", .serialized)
@MainActor
struct LoadSourceByConnectivityTests {

    private struct Fixture {
        let group: BillGroup
        let payer: UUID
        let debtor: UUID
        let expenses: FakeExpenseService
    }

    /// A group id is freshly generated, so `CacheService.shared` holds nothing for it — the same
    /// state every test in the settlement suites starts from.
    private func makeFixture() -> Fixture {
        let group = makeGroup()
        let payer = UUID(), debtor = UUID()
        let expense = makeExpense(payerID: payer, groupID: group.id)
        let expenses = FakeExpenseService()
        expenses.expenses = [expense]
        expenses.splits = [makeSplit(expenseID: expense.id, userID: debtor, amount: 10)]
        return Fixture(group: group, payer: payer, debtor: debtor, expenses: expenses)
    }

    @Test("Online, load() reads the service")
    func onlineReadsTheService() async {
        let fixture = makeFixture()
        let vm = GroupViewModel(group: fixture.group, groupService: FakeGroupService(),
                                expenseService: fixture.expenses,
                                settlementService: FakeSettlementService(),
                                currentUserIDProvider: { fixture.debtor },
                                isConnectedProvider: { true },
                                fetchTimeout: testFetchTimeout)
        await vm.load(showError: false)

        #expect(vm.expenses.count == 1)
        #expect(vm.balance(for: fixture.debtor) == -10)
    }

    /// Same fakes, same fixtures, one flag different — and the debt disappears without a sound.
    @Test("Offline with an empty cache yields a zero balance and no warning")
    func offlineWithEmptyCacheIsSilentlyZero() async {
        let fixture = makeFixture()
        let vm = GroupViewModel(group: fixture.group, groupService: FakeGroupService(),
                                expenseService: fixture.expenses,
                                settlementService: FakeSettlementService(),
                                currentUserIDProvider: { fixture.debtor },
                                isConnectedProvider: { false },
                                fetchTimeout: testFetchTimeout)
        await vm.load(showError: false)

        #expect(vm.expenses.isEmpty, "the offline branch reads the cache, never the service")
        #expect(vm.balance(for: fixture.debtor) == .zero)
        #expect(vm.errorAlert == nil, "going offline is not an error")
        // R2 raises the stale-data flag only for a group already known to have expenses. This
        // one is not, so the zero above is presented as authoritative — which is precisely why
        // an accidentally-offline test looks like a calculation bug.
        #expect(vm.balanceLoadFailed == false)
    }
}
