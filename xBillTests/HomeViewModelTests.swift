//
//  HomeViewModelTests.swift
//  xBillTests
//
//  HOME-01. `HomeViewModel` had **no `init`**: `GroupService.shared`, `ExpenseService.shared` and
//  `AuthService.shared` were stored properties, `SettlementService` and `NetworkMonitor` were
//  reached through `.shared` inline, and nothing in the test target could construct the type. The
//  screen every user lands on — and the only place cross-group balances are summed — had zero
//  unit coverage. These are its first tests.
//
//  Every view model here injects all five seams. See `GroupViewModelSettlementTests.swift` for
//  what omitting `isConnectedProvider` cost when it was left to the real `NWPathMonitor`.
//

import Foundation
import Testing
@testable import xBill

// MARK: - Fakes

@MainActor
final class FakeHomeGroupService: HomeGroupDataProviding {
    var groups: [BillGroup] = []
    var archivedGroups: [BillGroup] = []
    var members: [UUID: [User]] = [:]
    var fetchGroupsError: Error?

    private(set) var fetchGroupsCount = 0
    private(set) var fetchArchivedCount = 0
    private(set) var fetchMembersCount = 0
    private(set) var deletedGroupIDs: [UUID] = []

    /// Parks `fetchArchivedGroups` so a test can observe what else is in flight while it waits.
    let archivedGate = InterleavingGate()

    func fetchGroups(for userID: UUID) async throws -> [BillGroup] {
        fetchGroupsCount += 1
        if let fetchGroupsError { throw fetchGroupsError }
        return groups
    }

    func fetchArchivedGroups(for userID: UUID) async throws -> [BillGroup] {
        fetchArchivedCount += 1
        await archivedGate.waitIfArmed()
        return archivedGroups
    }

    func fetchMembers(groupID: UUID, includeInactive: Bool) async throws -> [User] {
        fetchMembersCount += 1
        return members[groupID] ?? []
    }

    func addMember(groupId: UUID, userId: UUID) async throws {}
    func removeMember(groupId: UUID, userId: UUID) async throws {}
    func updateGroup(_ group: BillGroup) async throws -> BillGroup { group }

    func createGroup(name: String, emoji: String, currency: String, createdBy: UUID) async throws -> BillGroup {
        BillGroup(id: UUID(), name: name, emoji: emoji, createdBy: createdBy,
                  isArchived: false, currency: currency, createdAt: Date())
    }

    func deleteGroup(groupId: UUID) async throws { deletedGroupIDs.append(groupId) }

    /// LIVE-01: every subscription Home asks for, in order, and the live end of each stream.
    /// Streams finish immediately unless a test opts in, so existing suites are unaffected.
    var keepRealtimeStreamsOpen = false
    private(set) var subscribedGroupIDs: [[UUID]] = []
    private(set) var realtimeContinuations: [AsyncStream<Void>.Continuation] = []

    /// LIVE-02: the next N subscribe attempts throw, as they do when the app opens offline.
    var realtimeFailuresRemaining = 0
    private(set) var realtimeAttempts = 0

    func groupChanges(userID: UUID, groupIDs: [UUID]) async throws -> AsyncStream<Void> {
        realtimeAttempts += 1
        if realtimeFailuresRemaining > 0 {
            realtimeFailuresRemaining -= 1
            throw URLError(.notConnectedToInternet)
        }
        subscribedGroupIDs.append(groupIDs)
        guard keepRealtimeStreamsOpen else { return AsyncStream { $0.finish() } }
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        realtimeContinuations.append(continuation)
        return stream
    }

    // MARK: PERF-02

    /// `nil` means the RPC is unavailable and the view model should fall back to the per-group
    /// path — which is what an undeployed migration looks like from the client.
    var balanceRows: [GroupBalanceRow]?
    var balanceRowsError: Error?
    private(set) var groupBalancesCount = 0

    /// Parks the RPC, so a test can see what else is in flight while it waits.
    let balancesGate = InterleavingGate()

    func groupBalances() async throws -> [GroupBalanceRow] {
        groupBalancesCount += 1
        await balancesGate.waitIfArmed()
        if let balanceRowsError { throw balanceRowsError }
        guard let balanceRows else { throw AppError.serverError("no rows configured") }
        return balanceRows
    }
}

@MainActor
final class FakeHomeExpenseService: HomeExpenseDataProviding {
    var expenses: [UUID: [Expense]] = [:]
    var splits: [Split] = []

    private(set) var fetchExpensesCount = 0

    /// Parks `fetchExpenses`, which puts a `computeBalances` run in flight — after it has read
    /// `groups` and built its task group, but before it has any result to publish.
    let fetchGate = InterleavingGate()

    func fetchExpenses(groupID: UUID, limit: Int?) async throws -> [Expense] {
        fetchExpensesCount += 1
        await fetchGate.waitIfArmed()
        return expenses[groupID] ?? []
    }

    /// Home no longer fetches splits — `get_group_balances()` folds them into the balance. Kept
    /// because `ExpenseDataProviding` requires it and other suites use this fake.
    func fetchSplits(expenseIDs: [UUID]) async throws -> [Split] {
        splits.filter { expenseIDs.contains($0.expenseID) }
    }

    var mySplitsError: Error?
    private(set) var mySplitsCount = 0
    private(set) var mySplitsSince: Date?
    func fetchSplits(userID: UUID, since: Date) async throws -> [Split] {
        mySplitsCount += 1
        mySplitsSince = since
        if let mySplitsError { throw mySplitsError }
        return splits.filter { $0.userID == userID }
    }

    private(set) var deletedExpenseIDs: [UUID] = []
    var deleteError: Error?
    func deleteExpense(id: UUID) async throws {
        if let deleteError { throw deleteError }
        deletedExpenseIDs.append(id)
    }
    func fetchDueRecurringExpenses(groupID: UUID) async throws -> [Expense] { [] }
    func createRecurringInstance(templateID: UUID, expectedNextOccurrence: Date,
                                 newNextOccurrence: Date) async throws -> Expense? { nil }
    func notifySettlementRecorded(settlementID: UUID) async {}

    func createExpense(
        groupID: UUID, title: String, amount: Decimal, currency: String,
        payerID: UUID, category: Expense.Category, notes: String?, splits: [SplitInput],
        originalAmount: Decimal?, originalCurrency: String?,
        recurrence: Expense.Recurrence, nextOccurrenceDate: Date?
    ) async throws -> Expense {
        Expense(id: UUID(), groupID: groupID, title: title, amount: amount, currency: currency,
                payerID: payerID, category: category, notes: notes, receiptURL: nil,
                originalAmount: originalAmount, originalCurrency: originalCurrency,
                recurrence: recurrence, nextOccurrenceDate: nextOccurrenceDate, createdAt: Date())
    }
}

// MARK: - Fixture

@MainActor
private struct HomeFixture {
    let alice = UUID()
    let bob = UUID()
    let group: BillGroup
    let expense: Expense
    let groups = FakeHomeGroupService()
    let expenses = FakeHomeExpenseService()

    /// Alice paid 30; Bob owes 10 of it. Seen as Bob, the net is **-10**.
    init() {
        let groupID = UUID()
        group = BillGroup(id: groupID, name: "Trip", emoji: "✈️", createdBy: alice,
                          isArchived: false, currency: "USD", createdAt: Date())
        expense = Expense(id: UUID(), groupID: groupID, title: "Dinner", amount: 30,
                          currency: "USD", payerID: alice, category: .food, notes: nil,
                          receiptURL: nil, originalAmount: nil, originalCurrency: nil,
                          recurrence: .none, nextOccurrenceDate: nil, createdAt: Date())
        groups.groups = [group]
        groups.members[groupID] = [
            User(id: alice, email: "alice@example.com", displayName: "Alice",
                 avatarURL: nil, isActive: true, createdAt: Date()),
            User(id: bob, email: "bob@example.com", displayName: "Bob",
                 avatarURL: nil, isActive: true, createdAt: Date())
        ]
        expenses.expenses[groupID] = [expense]
        // Balances come from `get_group_balances()` now, not from splits — the fixture mirrors the
        // deployed world, where the RPC answers. Alice paid 30 and Bob owes 10 of it.
        groups.balanceRows = [
            GroupBalanceRow(groupID: groupID, currency: "USD", userID: bob,
                            email: "bob@example.com", displayName: "Bob", avatarURL: nil,
                            venmoHandle: nil, paypalHandle: nil, isActive: true,
                            createdAt: Date(), balance: "-10.00"),
            GroupBalanceRow(groupID: groupID, currency: "USD", userID: alice,
                            email: "alice@example.com", displayName: "Alice", avatarURL: nil,
                            venmoHandle: nil, paypalHandle: nil, isActive: true,
                            createdAt: Date(), balance: "10.00")
        ]
    }

    var currentUser: User {
        User(id: bob, email: "bob@example.com", displayName: "Bob",
             avatarURL: nil, isActive: true, createdAt: Date())
    }

    /// Spotlight indexing and the widget reload are stubbed out. Both are XPC calls to system
    /// daemons; a unit suite has no business writing to the simulator's real Spotlight index, and
    /// their cost under a parallel run is not something the test controls.
    func makeViewModel(connected: Bool = true) -> HomeViewModel {
        let user = currentUser
        return HomeViewModel(groupService: groups,
                             expenseService: expenses,
                             currentUserProvider: { user },
                             isConnectedProvider: { connected },
                             indexGroupsForSearch: { _ in },
                             reloadWidgets: { },
                             realtimeRetryDelay: { _ in .milliseconds(10) })
    }
}

// MARK: - loadAll

@Suite("HomeViewModel — loadAll", .serialized)
@MainActor
struct HomeViewModelLoadTests {

    @Test("Without a current user, loadAll does nothing at all")
    func noCurrentUserIsANoOp() async {
        let fixture = HomeFixture()
        let vm = fixture.makeViewModel()
        // `loadCurrentUser()` deliberately not called.
        await vm.loadAll()

        #expect(fixture.groups.fetchGroupsCount == 0)
        #expect(vm.groups.isEmpty)
        #expect(vm.errorAlert == nil, "there is nothing to report — the user simply is not loaded yet")
    }

    @Test("Online, loadAll sums the balance across the user's groups")
    func onlineComputesBalances() async {
        let fixture = HomeFixture()
        let vm = fixture.makeViewModel()
        await vm.loadCurrentUser()
        await vm.loadAll()

        #expect(vm.groups.map(\.id) == [fixture.group.id])
        #expect(vm.totalOwing == 10, "Bob owes Alice 10")
        #expect(vm.totalOwed == .zero)
        #expect(vm.netBalance == -10)
        #expect(vm.groupNetBalances[fixture.group.id] == -10)
        #expect(vm.groupMemberCounts[fixture.group.id] == 2)
        #expect(vm.recentExpenses.map(\.expense.id) == [fixture.expense.id])
        #expect(vm.errorAlert == nil)
    }

    /// Home no longer fetches settlements, splits or members: `get_group_balances()` folds all
    /// three into one server-side figure. Two tests lived here that drove
    /// `FakeSettlementService` — one for a settlement cancelling a debt, one for a settlements
    /// fetch failure raising the stale warning. Both asserted arithmetic the client stopped doing,
    /// so they were removed rather than rewritten to assert nothing: the settlement maths is now
    /// the SQL's job (migration 059 reproduces `SplitCalculator.netBalances`, including the
    /// self-split and null-payer rules), and the stale warning is covered below by the balances
    /// request failing.

    /// The mirror of FLAKE-02, from the other side: offline must read the cache and must not
    /// reach the service. `CacheService.shared` is a process-wide singleton, so this test asserts
    /// what was *not* called rather than seeding it — seeding would reintroduce exactly the kind
    /// of shared-state coupling FLAKE-02 and FLAKE-03 removed.
    @Test("Offline, loadAll never touches the network")
    func offlineDoesNotReachTheService() async {
        let fixture = HomeFixture()
        let vm = fixture.makeViewModel(connected: false)
        await vm.loadCurrentUser()
        await vm.loadAll()

        #expect(fixture.groups.fetchGroupsCount == 0)
        #expect(fixture.expenses.fetchExpensesCount == 0)
        #expect(vm.totalOwed == .zero)
        #expect(vm.totalOwing == .zero)
    }
}

// MARK: - The concurrency the load order depends on

@Suite("HomeViewModel — load ordering", .serialized)
@MainActor
struct HomeViewModelOrderingTests {

    /// Pins the 2026-09-10 change. `loadAll` used to `await loadArchivedGroups()` before
    /// `computeBalances(for:)`, putting a whole round trip for data **Home does not render** ahead
    /// of the numbers the user is waiting for. They run concurrently now.
    ///
    /// Asserting only that both finished would pass just as well if they were re-serialised. So
    /// this parks the archived fetch and checks that the balance fetches have *already started*
    /// while it is still in flight — the overlap itself, not its result.
    @Test("The balances do not wait for the archived-groups fetch")
    func balancesOverlapTheArchivedFetch() async {
        let fixture = HomeFixture()
        let vm = fixture.makeViewModel()
        await vm.loadCurrentUser()

        fixture.groups.archivedGate.arm()
        let load = Task { await vm.loadAll() }

        await fixture.groups.archivedGate.waitUntilParked()

        // Reaching the gate only means the archived task suspended; the balances task is enqueued
        // on the same actor and may not have been scheduled yet. Yield until it has, rather than
        // asserting into that gap — the first draft of this test failed for exactly that reason.
        // The bound still discriminates: were the two re-serialised, `computeBalances` could not
        // start at all while the archived fetch is parked, so no number of yields would satisfy it.
        var yields = 0
        while fixture.expenses.fetchExpensesCount == 0 && yields < 200 {
            await Task.yield()
            yields += 1
        }
        #expect(fixture.expenses.fetchExpensesCount > 0,
                "the balance fetches must be under way while the archived fetch is still parked")

        fixture.groups.archivedGate.release()
        await load.value

        #expect(vm.netBalance == -10, "and the load must still finish correctly")
    }

    /// Three callers hit `loadAll` on every cold launch — `MainTabView.task`,
    /// `startRealtimeUpdates`'s bootstrap, and `didBecomeActive` — within about 300 ms of each
    /// other. Measured on device before this was fixed: three full round trips, with Home's
    /// numbers landing only when the last finished, 723–973 ms in.
    @Test("Overlapping loads share one fetch instead of repeating it")
    func overlappingLoadsAreDeduplicated() async {
        let fixture = HomeFixture()
        let vm = fixture.makeViewModel()
        await vm.loadCurrentUser()

        fixture.expenses.fetchGate.arm()
        let first = Task { await vm.loadAll() }
        await fixture.expenses.fetchGate.waitUntilParked()

        // The two redundant launch callers, arriving while the first load is still fetching.
        let second = Task { await vm.loadAll() }
        let third = Task { await vm.loadAll() }
        await Task.yield()

        fixture.expenses.fetchGate.release()
        await first.value
        await second.value
        await third.value

        #expect(fixture.groups.fetchGroupsCount == 1,
                "three callers, one fetch — this was 3 before the fix")
        #expect(vm.netBalance == -10, "and every caller still sees a loaded screen")
    }

    /// The joiners must not return early: a caller that gets nothing would end pull-to-refresh's
    /// spinner instantly, which is indistinguishable from a refresh that failed.
    @Test("A joined caller waits for the running load rather than returning empty")
    func joinedCallerWaitsForTheResult() async {
        let fixture = HomeFixture()
        let vm = fixture.makeViewModel()
        await vm.loadCurrentUser()

        fixture.expenses.fetchGate.arm()
        let first = Task { await vm.loadAll() }
        await fixture.expenses.fetchGate.waitUntilParked()

        var joinerFinished = false
        let joiner = Task {
            await vm.loadAll()
            joinerFinished = true
        }
        await Task.yield()
        #expect(joinerFinished == false, "it must still be waiting while the load is parked")

        fixture.expenses.fetchGate.release()
        await first.value
        await joiner.value
        #expect(joinerFinished)
        #expect(vm.netBalance == -10)
    }

    /// `perGroupFetchesOverlap` stood here. It pinned PERF-01 — that within one group the four
    /// fetches did not queue behind each other — by parking one and asserting its siblings had
    /// already started.
    ///
    /// **Removed with the code it described, not because it failed.** PERF-02 moved the members,
    /// splits and settlements fetches to the server, and removing the local fallback deleted the
    /// last caller. Nothing client-side does per-group balance fetching any more, so there is no
    /// ordering left to assert. What replaced it is `expensesOverlapTheBalancesRequest`, which
    /// pins the ordering that now exists: expenses alongside the balances request, one round trip
    /// rather than two.

    /// A realtime event and a pull-to-refresh both call `loadAll`, and nothing serialises them.
    ///
    /// `computeBalances(for:)` guards on `isComputingBalances` and, before this was fixed, simply
    /// **returned** when a run was already in flight. That is only harmless while both callers see
    /// the same group list. The ordering below is the one that hurts, and it is the ordering a
    /// realtime event produces:
    ///
    ///   1. load #1 reads `groups`, starts computing, and is still fetching
    ///   2. a group appears; load #2 fetches the **new** list and assigns it
    ///   3. load #2's recompute is dropped, because #1 is still running
    ///   4. #1 finishes and publishes totals for the list it read in step 1
    ///
    /// Home then renders a total that omits a group it is simultaneously listing. Both `await`s
    /// returned, nothing threw, and the numbers are simply wrong — the same silent shape as
    /// FLAKE-02.
    @Test("A load that arrives while balances are in flight is not silently dropped")
    func overlappingLoadStillRecomputes() async {
        let fixture = HomeFixture()
        let vm = fixture.makeViewModel()
        await vm.loadCurrentUser()

        // 1. Park load #1 inside its balance computation.
        fixture.expenses.fetchGate.arm()
        let first = Task { await vm.loadAll() }
        await fixture.expenses.fetchGate.waitUntilParked()

        // 2. A second group appears — the case a realtime event exists to deliver.
        let second = BillGroup(id: UUID(), name: "Flat", emoji: "🏠", createdBy: fixture.alice,
                               isArchived: false, currency: "USD", createdAt: Date())
        let secondExpense = Expense(id: UUID(), groupID: second.id, title: "Rent", amount: 100,
                                    currency: "USD", payerID: fixture.alice, category: .other,
                                    notes: nil, receiptURL: nil, originalAmount: nil,
                                    originalCurrency: nil, recurrence: .none,
                                    nextOccurrenceDate: nil, createdAt: Date())
        fixture.groups.groups = [fixture.group, second]
        fixture.groups.members[second.id] = fixture.groups.members[fixture.group.id]
        fixture.expenses.expenses[second.id] = [secondExpense]
        // The server knows about the new group too — balances are all-or-nothing now, so rows
        // covering only the first group would correctly refuse to publish a partial total.
        fixture.groups.balanceRows?.append(contentsOf: [
            GroupBalanceRow(groupID: second.id, currency: "USD", userID: fixture.bob,
                            email: "bob@example.com", displayName: "Bob", avatarURL: nil,
                            venmoHandle: nil, paypalHandle: nil, isActive: true,
                            createdAt: Date(), balance: "-25.00"),
            GroupBalanceRow(groupID: second.id, currency: "USD", userID: fixture.alice,
                            email: "alice@example.com", displayName: "Alice", avatarURL: nil,
                            venmoHandle: nil, paypalHandle: nil, isActive: true,
                            createdAt: Date(), balance: "25.00")
        ])

        // 3. The realtime stream's load — `force`, because the event says the row changed now.
        //    It joins #1 rather than racing it, and requires one further pass afterwards. Started
        //    as a task, not awaited here: it cannot finish until #1 does, and #1 is parked.
        let second_load = Task { await vm.loadAll(force: true) }
        await Task.yield()

        // 4. Let #1 finish. Its totals derive from the list it read before step 2, so the forced
        //    pass is the only thing that can pick the new group up.
        fixture.expenses.fetchGate.release()
        await first.value
        await second_load.value

        #expect(vm.groups.count == 2, "the new group is listed…")
        #expect(vm.groupNetBalances[second.id] == -25, "…so its balance must be there too")
        #expect(vm.netBalance == -35)
    }
}

// MARK: - PERF-02 — one request instead of three per group

/// `get_group_balances()` replaces the per-group members, splits and settlements fetches. These
/// pin the two things that make it worth doing (one call regardless of group count, and the same
/// numbers as the path it replaces) and the one that makes it safe to ship (a failure falls back
/// rather than showing nothing).
@Suite("HomeViewModel — balances from the server", .serialized)
@MainActor
struct HomeViewModelServerBalanceTests {

    private static let alice = UUID()
    private static let bob   = UUID()

    private static func row(group: UUID, user: UUID, name: String,
                            active: Bool = true, balance: String) -> GroupBalanceRow {
        GroupBalanceRow(
            groupID: group, currency: "USD", userID: user,
            email: "\(name.lowercased())@example.com", displayName: name,
            avatarURL: nil, venmoHandle: nil, paypalHandle: nil,
            isActive: active, createdAt: Date(), balance: balance)
    }

    /// Two groups, so "one call" is distinguishable from "one call per group".
    private func twoGroupFixture() -> (HomeFixture, BillGroup) {
        let fixture = HomeFixture()
        let second = BillGroup(id: UUID(), name: "Flat", emoji: "🏠", createdBy: Self.alice,
                               isArchived: false, currency: "USD", createdAt: Date())
        fixture.groups.groups = [fixture.group, second]
        fixture.groups.balanceRows = [
            Self.row(group: fixture.group.id, user: fixture.bob,   name: "Bob",   balance: "-10.00"),
            Self.row(group: fixture.group.id, user: fixture.alice, name: "Alice", balance: "10.00"),
            Self.row(group: second.id,        user: fixture.bob,   name: "Bob",   balance: "-25.50"),
            Self.row(group: second.id,        user: fixture.alice, name: "Alice", balance: "25.50")
        ]
        return (fixture, second)
    }

    @Test("Two groups cost one balances request, not three fetches each")
    func oneRequestForEveryGroup() async {
        let (fixture, _) = twoGroupFixture()
        let vm = fixture.makeViewModel()
        await vm.loadCurrentUser()
        await vm.loadAll()

        #expect(fixture.groups.groupBalancesCount == 1, "one call, for both groups")
        #expect(fixture.groups.fetchMembersCount == 0, "members come from the same response")
        // Expenses are still per-group: the Recent Expenses list needs the rows themselves.
        #expect(fixture.expenses.fetchExpensesCount == 2)
    }

    @Test("The totals match what the rows say")
    func totalsComeFromTheRows() async {
        let (fixture, second) = twoGroupFixture()
        let vm = fixture.makeViewModel()
        await vm.loadCurrentUser()
        await vm.loadAll()

        #expect(vm.groupNetBalances[fixture.group.id] == Decimal(string: "-10.00"))
        #expect(vm.groupNetBalances[second.id] == Decimal(string: "-25.50"))
        #expect(vm.totalOwing == Decimal(string: "35.50"))
        #expect(vm.totalOwed == .zero)
        #expect(vm.groupMemberCounts[fixture.group.id] == 2)
        #expect(vm.errorAlert == nil)
    }

    /// Fractional balances must accumulate exactly across groups.
    ///
    /// This is what `balance` crossing as a *string* buys. It asserts the outcome — an exact sum —
    /// rather than trying to demonstrate a particular float artefact: an earlier version of this
    /// test claimed `Decimal(10.10)` differs from `Decimal(string: "10.10")` and it does not, so
    /// that assertion could never have failed. Summed cents are the property worth pinning.
    @Test("Fractional balances accumulate exactly across groups")
    func fractionalBalancesAccumulateExactly() async {
        let (fixture, second) = twoGroupFixture()
        fixture.groups.balanceRows = [
            Self.row(group: fixture.group.id, user: fixture.bob,   name: "Bob",   balance: "-10.10"),
            Self.row(group: fixture.group.id, user: fixture.alice, name: "Alice", balance: "10.10"),
            Self.row(group: second.id,        user: fixture.bob,   name: "Bob",   balance: "-20.20"),
            Self.row(group: second.id,        user: fixture.alice, name: "Alice", balance: "20.20")
        ]
        let vm = fixture.makeViewModel()
        await vm.loadCurrentUser()
        await vm.loadAll()

        #expect(vm.totalOwing == Decimal(string: "30.30"), "cents must not drift in the sum")
        #expect(vm.netBalance == Decimal(string: "-30.30"))
    }

    /// Inactive members still appear — they can hold a balance — but must not be counted as
    /// members of the group.
    @Test("A removed member keeps their balance and leaves the member count")
    func inactiveMemberCounted() async {
        let fixture = HomeFixture()
        fixture.groups.balanceRows = [
            Self.row(group: fixture.group.id, user: fixture.bob, name: "Bob", balance: "-10.00"),
            Self.row(group: fixture.group.id, user: fixture.alice, name: "Alice",
                     active: false, balance: "10.00")
        ]
        let vm = fixture.makeViewModel()
        await vm.loadCurrentUser()
        await vm.loadAll()

        #expect(vm.groupMemberCounts[fixture.group.id] == 1, "only the active one is counted")
        #expect(vm.groupNetBalances[fixture.group.id] == Decimal(string: "-10.00"))
    }

    /// PERF-03. PERF-02 cut the request count but not the depth of the critical path: the expense
    /// fetches ran *after* the RPC returned, so it was still two sequential round trips and the
    /// clock did not move. Expenses depend only on the group list, so they now start with the RPC.
    ///
    /// Asserting the totals would pass equally well if they were chained again, so this parks the
    /// RPC and checks the expense fetches have already gone out.
    @Test("The expense fetches do not wait for the balances RPC")
    func expensesOverlapTheBalancesRequest() async {
        let (fixture, _) = twoGroupFixture()
        let vm = fixture.makeViewModel()
        await vm.loadCurrentUser()

        fixture.groups.balancesGate.arm()
        let load = Task { await vm.loadAll() }
        await fixture.groups.balancesGate.waitUntilParked()

        // Bounded yield: reaching the gate only means the RPC suspended, not that the expense
        // tasks have been scheduled. Chained again, they could not start at all while it is
        // parked, so the bound still discriminates.
        var yields = 0
        while fixture.expenses.fetchExpensesCount < 2 && yields < 200 {
            await Task.yield()
            yields += 1
        }
        #expect(fixture.expenses.fetchExpensesCount == 2,
                "both groups' expenses must be in flight while the RPC is still parked")

        fixture.groups.balancesGate.release()
        await load.value
        #expect(vm.totalOwing == Decimal(string: "35.50"), "and the result must still be right")
    }

    /// There is no local fallback any more, so a failed balances request must not leave zeros on
    /// screen. A zero reads as "settled up" — it would tell someone a debt had been paid.
    @Test("A failed balances request keeps the previous figures and warns")
    func failureKeepsPreviousFigures() async {
        let fixture = HomeFixture()
        let vm = fixture.makeViewModel()
        await vm.loadCurrentUser()
        await vm.loadAll()
        #expect(vm.netBalance == -10, "a good load first")

        // Now the request starts failing, and a refresh arrives.
        fixture.groups.balanceRowsError = AppError.serverError("balances unavailable")
        await vm.loadAll()

        #expect(vm.netBalance == -10, "the last known figure stays — NOT replaced by zero")
        #expect(vm.errorAlert?.title == "Some balances may be stale")
    }

    /// Recent Expenses does not depend on the balances, so it still refreshes when they fail.
    @Test("A failed balances request still refreshes the expense list")
    func failureStillRefreshesTheList() async {
        let fixture = HomeFixture()
        fixture.groups.balanceRowsError = AppError.serverError("balances unavailable")
        let vm = fixture.makeViewModel()
        await vm.loadCurrentUser()
        await vm.loadAll()

        #expect(vm.recentExpenses.map(\.expense.id) == [fixture.expense.id])
        #expect(vm.errorAlert?.title == "Some balances may be stale")
    }

    /// A balance that will not parse must never be read as zero, and must not take only *its* group
    /// down either: dropping one group would understate the total across all of them.
    @Test("An unparseable balance leaves every group's figures alone")
    func unparseableBalanceIsAllOrNothing() async {
        let fixture = HomeFixture()
        let vm = fixture.makeViewModel()
        await vm.loadCurrentUser()
        await vm.loadAll()
        #expect(vm.netBalance == -10)

        fixture.groups.balanceRows = [
            Self.row(group: fixture.group.id, user: fixture.bob, name: "Bob", balance: "not a number")
        ]
        await vm.loadAll()

        #expect(vm.netBalance == -10, "rather than reporting a settled group")
        #expect(vm.errorAlert?.title == "Some balances may be stale")
    }
}

// MARK: - deleteExpense (EDIT-04)

@Suite("HomeViewModel — deleteExpense", .serialized)
@MainActor
struct HomeViewModelDeleteTests {

    @Test("Delete from Home actually deletes, then reloads")
    func deleteReachesTheServerAndReloads() async {
        let fixture = HomeFixture()
        let vm = fixture.makeViewModel()
        await vm.loadCurrentUser()
        let before = fixture.groups.fetchGroupsCount
        let id = UUID()
        await vm.deleteExpense(id: id)
        #expect(fixture.expenses.deletedExpenseIDs == [id])
        #expect(fixture.groups.fetchGroupsCount > before, "Home must reload so the row disappears")
        #expect(vm.errorAlert == nil)
    }

    @Test("A refused delete is reported, not swallowed")
    func refusedDeleteIsReported() async {
        struct Refused: Error {}
        let fixture = HomeFixture()
        fixture.expenses.deleteError = Refused()
        let vm = fixture.makeViewModel()
        await vm.loadCurrentUser()
        await vm.deleteExpense(id: UUID())
        #expect(vm.errorAlert != nil)
    }
}



// MARK: - LIVE-01 realtime subscription

@Suite("HomeViewModel — realtime follows the group set", .serialized)
@MainActor
struct HomeViewModelRealtimeTests {

    /// Polls the main actor until `condition` holds or the deadline passes.
    private func eventually(_ seconds: Double = 5, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    /// The channel's filters are fixed at subscribe time. Before LIVE-01 Home subscribed once, so a
    /// group joined afterwards was never listened to: its expenses, and now its settlements, could
    /// change without Home hearing.
    @Test("a new group in the list re-subscribes with it included")
    func newGroupResubscribes() async {
        let f = HomeFixture()
        f.groups.keepRealtimeStreamsOpen = true
        let vm = f.makeViewModel()
        await vm.loadCurrentUser()
        vm.startRealtimeUpdates()
        #expect(await eventually { f.groups.subscribedGroupIDs.count == 1 })
        #expect(f.groups.subscribedGroupIDs.first.map(Set.init) == [f.group.id])

        let joined = BillGroup(id: UUID(), name: "New", emoji: "🎉", createdBy: f.alice,
                               isArchived: false, currency: "USD", createdAt: Date())
        f.groups.groups.append(joined)
        f.groups.realtimeContinuations.last?.yield()

        #expect(await eventually { f.groups.subscribedGroupIDs.count == 2 })
        #expect(f.groups.subscribedGroupIDs.last.map(Set.init) == [f.group.id, joined.id])
    }

    /// An ordinary event (an expense edited) must not tear the channel down and rebuild it.
    @Test("an event that leaves the group set alone keeps the subscription")
    func unchangedGroupsKeepSubscription() async {
        let f = HomeFixture()
        f.groups.keepRealtimeStreamsOpen = true
        let vm = f.makeViewModel()
        await vm.loadCurrentUser()
        vm.startRealtimeUpdates()
        #expect(await eventually { f.groups.subscribedGroupIDs.count == 1 })
        let loadsBefore = f.groups.fetchGroupsCount

        f.groups.realtimeContinuations.last?.yield()

        #expect(await eventually { f.groups.fetchGroupsCount > loadsBefore })
        try? await Task.sleep(for: .milliseconds(200))
        #expect(f.groups.subscribedGroupIDs.count == 1)
    }

    /// LIVE-02: before this, a failed subscribe was swallowed and never retried, so a phone that
    /// opened offline left Home manual for the whole session.
    @Test("a failed subscribe is retried until it succeeds")
    func failedSubscribeIsRetried() async {
        let f = HomeFixture()
        f.groups.keepRealtimeStreamsOpen = true
        f.groups.realtimeFailuresRemaining = 2
        let vm = f.makeViewModel()
        await vm.loadCurrentUser()
        vm.startRealtimeUpdates()
        defer { vm.stopRealtimeUpdates() }

        #expect(await eventually { f.groups.subscribedGroupIDs.count == 1 })
        #expect(f.groups.realtimeAttempts == 3)

        // And the subscription that finally succeeded is live: an event reloads Home.
        let loadsBefore = f.groups.fetchGroupsCount
        f.groups.realtimeContinuations.last?.yield()
        #expect(await eventually { f.groups.fetchGroupsCount > loadsBefore })
    }

    /// A channel that closes must be re-opened, and Home must reload once on re-subscribing:
    /// Supabase does not replay events sent while nobody was listening.
    @Test("a closed channel re-subscribes and reloads what it missed")
    func closedChannelResubscribesAndReloads() async {
        let f = HomeFixture()
        f.groups.keepRealtimeStreamsOpen = true
        let vm = f.makeViewModel()
        await vm.loadCurrentUser()
        vm.startRealtimeUpdates()
        defer { vm.stopRealtimeUpdates() }
        #expect(await eventually { f.groups.subscribedGroupIDs.count == 1 })
        let loadsBefore = f.groups.fetchGroupsCount

        f.groups.realtimeContinuations.last?.finish()

        #expect(await eventually { f.groups.subscribedGroupIDs.count == 2 })
        #expect(await eventually { f.groups.fetchGroupsCount > loadsBefore })
    }

    @Test("retry waits grow and level off at a minute")
    func retryDelayBacksOff() {
        let d = (1...8).map { HomeViewModel.defaultRealtimeRetryDelay(attempt: $0) }
        #expect(d == [.seconds(2), .seconds(4), .seconds(8), .seconds(16), .seconds(32),
                      .seconds(60), .seconds(60), .seconds(60)])
    }
}

@Suite("HomeViewModel: spending", .serialized)
@MainActor
struct HomeViewModelSpendingTests {
    @Test("loadAll publishes this month's share from the user's own splits")
    func spendingFromMySplits() async {
        let fixture = HomeFixture()
        fixture.expenses.splits = [Split(id: UUID(), expenseID: fixture.expense.id, userID: fixture.bob, amount: 10)]
        let vm = fixture.makeViewModel()
        await vm.loadCurrentUser()
        await vm.loadAll()
        #expect(vm.allExpenses.map(\.id) == [fixture.expense.id])
        #expect(vm.spending?.thisMonth == [.init(currency: "USD", total: 10)])
        #expect(fixture.expenses.mySplitsCount == 1)
    }

    /// Review finding: an unbounded "every split I ever had" request hits PostgREST's row cap
    /// (1000 by default) and silently under-counts. The request is bounded to the summary's window.
    @Test("The splits request is bounded to the six-month window")
    func splitsRequestIsBounded() async {
        let fixture = HomeFixture()
        let vm = fixture.makeViewModel()
        await vm.loadCurrentUser()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 12))!
        await vm.loadSpending(now: now, calendar: calendar)
        #expect(fixture.expenses.mySplitsSince == calendar.date(from: DateComponents(year: 2026, month: 7, day: 1)))
    }

    @Test("If the splits request fails: no card, no alert, balances untouched")
    func splitsFailureHidesCardSilently() async {
        let fixture = HomeFixture()
        fixture.expenses.mySplitsError = URLError(.timedOut)
        let vm = fixture.makeViewModel()
        await vm.loadCurrentUser()
        await vm.loadAll()
        #expect(vm.spending == nil)
        #expect(vm.errorAlert == nil)
        #expect(vm.netBalance == -10)
    }
}
