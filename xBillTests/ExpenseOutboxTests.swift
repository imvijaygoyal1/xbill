import Foundation
import Testing
@testable import xBill

final class NeverSender: ExpenseOutboxSending {
    func createExpense(groupID: UUID, title: String, amount: Decimal, currency: String, payerID: UUID,
                       category: Expense.Category, notes: String?, splits: [SplitInput],
                       originalAmount: Decimal?, originalCurrency: String?,
                       recurrence: Expense.Recurrence, nextOccurrenceDate: Date?,
                       clientID: UUID) async throws -> Expense {
        Issue.record("storage tests must not send"); throw URLError(.notConnectedToInternet)
    }
    func notifyExpenseAdded(expenseID: UUID) async {}
}

enum OutboxFixture {
    static func tempURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("outbox-\(UUID().uuidString)")
            .appendingPathComponent("expense-outbox.json")
    }
    static func item(owner: UUID, group: UUID, title: String = "Taxi",
                     amount: String = "12.34", createdAt: Date = Date()) -> PendingExpense {
        PendingExpense(id: UUID(), ownerID: owner, groupID: group, title: title, amount: amount,
                       currency: "USD", payerID: owner, category: .transport, notes: nil,
                       splits: [.init(userID: owner, amount: amount)], recurrence: .none,
                       nextOccurrenceDate: nil, createdAt: createdAt, state: .waiting)
    }
}

@Suite("Expense outbox: storage")
@MainActor
struct ExpenseOutboxStorageTests {
    @Test("An enqueued item survives a relaunch, amount exact")
    func persistsAcrossInstances() {
        let url = OutboxFixture.tempURL(); let owner = UUID(); let group = UUID()
        let item = OutboxFixture.item(owner: owner, group: group, amount: "0.10")
        ExpenseOutbox(fileURL: url, sender: NeverSender()).enqueue(item)
        let reloaded = ExpenseOutbox(fileURL: url, sender: NeverSender())
        #expect(reloaded.items == [item])
        #expect(reloaded.items.first?.decimalAmount == Decimal(string: "0.10"))
    }

    @Test("Items are scoped to their owner and group")
    func scopedByOwnerAndGroup() {
        let outbox = ExpenseOutbox(fileURL: OutboxFixture.tempURL(), sender: NeverSender())
        let me = UUID(), other = UUID(), g1 = UUID(), g2 = UUID()
        outbox.enqueue(OutboxFixture.item(owner: me, group: g1))
        outbox.enqueue(OutboxFixture.item(owner: me, group: g2))
        outbox.enqueue(OutboxFixture.item(owner: other, group: g1))
        #expect(outbox.items(groupID: g1, ownerID: me).count == 1)
        #expect(outbox.count(ownerID: me) == 2)
        outbox.discardAll(ownerID: me)
        #expect(outbox.count(ownerID: me) == 0)
        #expect(outbox.count(ownerID: other) == 1)
    }

    @Test("Enqueueing the same draft twice keeps one item")
    func enqueueIsIdempotentByID() {
        let outbox = ExpenseOutbox(fileURL: OutboxFixture.tempURL(), sender: NeverSender())
        let item = OutboxFixture.item(owner: UUID(), group: UUID())
        outbox.enqueue(item); outbox.enqueue(item)
        #expect(outbox.items.count == 1)
    }

    @Test("A corrupt file starts empty instead of crashing")
    func corruptFileStartsEmpty() throws {
        let url = OutboxFixture.tempURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: url)
        #expect(ExpenseOutbox(fileURL: url, sender: NeverSender()).items.isEmpty)
    }

    @Test("splitInputs carries user and exact amount, all included")
    func splitInputsRoundTrip() throws {
        let owner = UUID()
        let inputs = try #require(OutboxFixture.item(owner: owner, group: UUID(), amount: "33.33").splitInputs())
        #expect(inputs.map(\.userID) == [owner])
        #expect(inputs.map(\.amount) == [Decimal(string: "33.33")!])
        #expect(inputs.allSatisfy { $0.isIncluded })
    }

    @Test("Only network failures count as network failures",
          arguments: [URLError.Code.notConnectedToInternet, .timedOut, .networkConnectionLost,
                      .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
                      .dataNotAllowed, .internationalRoamingOff])
    func networkCodes(code: URLError.Code) {
        #expect(ExpenseOutbox.isNetworkError(URLError(code)))
    }

    @Test("Server refusals and other errors are not network failures")
    func nonNetworkErrors() {
        #expect(!ExpenseOutbox.isNetworkError(URLError(.badServerResponse)))
        #expect(!ExpenseOutbox.isNetworkError(AppError.permissionDenied))
        #expect(!ExpenseOutbox.isNetworkError(CancellationError()))
    }
}

final class ScriptedSender: ExpenseOutboxSending, @unchecked Sendable {
    /// One entry per call: nil = succeed, an Error = throw it. Runs out → succeed.
    var script: [Error?] = []
    private(set) var clientIDs: [UUID] = []
    private(set) var notified: [UUID] = []
    var onCreate: (@MainActor () -> Void)?

    @MainActor
    func createExpense(groupID: UUID, title: String, amount: Decimal, currency: String, payerID: UUID,
                       category: Expense.Category, notes: String?, splits: [SplitInput],
                       originalAmount: Decimal?, originalCurrency: String?,
                       recurrence: Expense.Recurrence, nextOccurrenceDate: Date?,
                       clientID: UUID) async throws -> Expense {
        clientIDs.append(clientID)
        onCreate?()
        await Task.yield()
        if !script.isEmpty, let error = script.removeFirst() { throw error }
        return Expense(id: clientID, groupID: groupID, title: title, amount: amount, currency: currency,
                       payerID: payerID, category: category, notes: notes, receiptURL: nil,
                       originalAmount: nil, originalCurrency: nil, recurrence: recurrence,
                       nextOccurrenceDate: nextOccurrenceDate, createdAt: Date())
    }
    @MainActor func notifyExpenseAdded(expenseID: UUID) async { notified.append(expenseID) }
}

@Suite("Expense outbox: flush")
@MainActor
struct ExpenseOutboxFlushTests {
    let owner = UUID(), group = UUID()

    @Test("A flushed item is sent with its own id as p_id, removed, and notified")
    func sendsWithDraftID() async {
        let sender = ScriptedSender()
        let outbox = ExpenseOutbox(fileURL: OutboxFixture.tempURL(), sender: sender)
        let item = OutboxFixture.item(owner: owner, group: group)
        outbox.enqueue(item)
        await outbox.flush(ownerID: owner)
        #expect(sender.clientIDs == [item.id])
        #expect(sender.notified == [item.id])
        #expect(outbox.items.isEmpty)
        #expect(outbox.sentCount == 1)
    }

    @Test("Still offline: the item stays waiting, and the same id is sent next time")
    func sameIDIsSentOnEveryAttempt() async {
        let sender = ScriptedSender()
        sender.script = [URLError(.notConnectedToInternet)]
        let outbox = ExpenseOutbox(fileURL: OutboxFixture.tempURL(), sender: sender)
        let item = OutboxFixture.item(owner: owner, group: group)
        outbox.enqueue(item)
        await outbox.flush(ownerID: owner)
        #expect(outbox.items.first?.state == .waiting)
        await outbox.flush(ownerID: owner)
        #expect(sender.clientIDs == [item.id, item.id])
        #expect(outbox.items.isEmpty)
    }

    @Test("A server refusal marks the item failed and moves on to the next")
    func refusalMarksFailedAndContinues() async {
        let sender = ScriptedSender()
        sender.script = [AppError.permissionDenied, nil]
        let outbox = ExpenseOutbox(fileURL: OutboxFixture.tempURL(), sender: sender)
        let first = OutboxFixture.item(owner: owner, group: group, createdAt: Date(timeIntervalSince1970: 1))
        let second = OutboxFixture.item(owner: owner, group: group, createdAt: Date(timeIntervalSince1970: 2))
        outbox.enqueue(second); outbox.enqueue(first)
        await outbox.flush(ownerID: owner)
        #expect(sender.clientIDs == [first.id, second.id], "oldest first")
        guard case .failed = outbox.items.first(where: { $0.id == first.id })?.state else {
            Issue.record("refused item must be marked failed, not dropped"); return
        }
        #expect(!outbox.items.contains { $0.id == second.id })
    }

    @Test("A failed item is not resent by a plain flush, only by retry")
    func failedNeedsRetry() async {
        let sender = ScriptedSender()
        sender.script = [AppError.permissionDenied]
        let outbox = ExpenseOutbox(fileURL: OutboxFixture.tempURL(), sender: sender)
        let item = OutboxFixture.item(owner: owner, group: group)
        outbox.enqueue(item)
        await outbox.flush(ownerID: owner)
        await outbox.flush(ownerID: owner)
        #expect(sender.clientIDs.count == 1)
        await outbox.retry(id: item.id, ownerID: owner)
        #expect(sender.clientIDs == [item.id, item.id])
        #expect(outbox.items.isEmpty)
    }

    @Test("Another user's items are never sent")
    func onlyOwnersItems() async {
        let sender = ScriptedSender()
        let outbox = ExpenseOutbox(fileURL: OutboxFixture.tempURL(), sender: sender)
        outbox.enqueue(OutboxFixture.item(owner: UUID(), group: group))
        await outbox.flush(ownerID: owner)
        #expect(sender.clientIDs.isEmpty)
        #expect(outbox.items.count == 1)
    }

    @Test("Two overlapping flushes send each item once")
    func concurrentFlushSendsOnce() async {
        let sender = ScriptedSender()
        let outbox = ExpenseOutbox(fileURL: OutboxFixture.tempURL(), sender: sender)
        outbox.enqueue(OutboxFixture.item(owner: owner, group: group))
        async let a: Void = outbox.flush(ownerID: owner)
        async let b: Void = outbox.flush(ownerID: owner)
        _ = await (a, b)
        #expect(sender.clientIDs.count == 1)
    }

    /// Review finding: a send already on the wire can commit on the server and notify the group, so
    /// "discard" mid-send would tell the user something false. It is refused until the send settles.
    @Test("Discard is refused while that item is being sent, and works once it settles")
    func discardRefusedWhileSending() async {
        let sender = ScriptedSender()
        sender.script = [AppError.permissionDenied]
        let outbox = ExpenseOutbox(fileURL: OutboxFixture.tempURL(), sender: sender)
        let item = OutboxFixture.item(owner: owner, group: group)
        outbox.enqueue(item)
        var sendingDuringCreate: UUID?
        sender.onCreate = {
            sendingDuringCreate = outbox.sendingID
            outbox.discard(id: item.id)
        }
        await outbox.flush(ownerID: owner)
        #expect(sendingDuringCreate == item.id)
        #expect(outbox.sendingID == nil)
        guard case .failed = outbox.items.first(where: { $0.id == item.id })?.state else {
            Issue.record("the refused discard must leave the item, now marked failed"); return
        }
        outbox.discard(id: item.id)
        #expect(outbox.items.isEmpty)
    }

    @Test("An unreadable amount is marked failed, never sent")
    func unreadableAmountFails() async {
        let sender = ScriptedSender()
        let outbox = ExpenseOutbox(fileURL: OutboxFixture.tempURL(), sender: sender)
        outbox.enqueue(OutboxFixture.item(owner: owner, group: group, amount: "abc"))
        await outbox.flush(ownerID: owner)
        #expect(sender.clientIDs.isEmpty)
        guard case .failed = outbox.items.first?.state else { Issue.record("expected failed"); return }
    }
}
