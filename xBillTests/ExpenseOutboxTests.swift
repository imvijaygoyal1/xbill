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
