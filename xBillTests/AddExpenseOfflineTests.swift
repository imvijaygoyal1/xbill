import Foundation
import Testing
@testable import xBill

@Suite("Add expense: offline save")
@MainActor
struct AddExpenseOfflineTests {
    let me = UUID(), friend = UUID()

    func makeVM(connected: Bool, sender: ScriptedSender, outbox: ExpenseOutbox,
                currency: String = "USD") -> AddExpenseViewModel {
        let group = BillGroup(id: UUID(), name: "Trip", emoji: "✈️", createdBy: me,
                              isArchived: false, currency: currency, createdAt: Date())
        let members = [
            User(id: me, email: "me@example.com", displayName: "Me", avatarURL: nil, isActive: true, createdAt: Date()),
            User(id: friend, email: "f@example.com", displayName: "Friend", avatarURL: nil, isActive: true, createdAt: Date())
        ]
        let vm = AddExpenseViewModel(group: group, members: members, currentUserID: me,
                                     expenseCreator: sender, outbox: outbox,
                                     isConnectedProvider: { connected })
        vm.title = "Taxi"
        vm.amountText = "10.01"
        vm.recomputeSplits()
        return vm
    }

    @Test("Offline: Save queues the draft under its draftID, sends nothing, and closes")
    func offlineQueues() async throws {
        let sender = ScriptedSender()
        let outbox = ExpenseOutbox(fileURL: OutboxFixture.tempURL(), sender: sender)
        let vm = makeVM(connected: false, sender: sender, outbox: outbox)
        await vm.save()
        let item = try #require(outbox.items.first)
        #expect(item.id == vm.draftID)
        #expect(item.decimalAmount == Decimal(string: "10.01"))
        #expect(item.ownerID == me)
        #expect(item.splits.count == 2)
        #expect(sender.clientIDs.isEmpty)
        #expect(vm.isSaved && vm.isQueued && vm.savedExpense == nil)
        #expect(vm.errorAlert == nil)
    }

    @Test("Online but the request fails on the network: queued")
    func networkFailureQueues() async {
        let sender = ScriptedSender()
        sender.script = [URLError(.networkConnectionLost)]
        let outbox = ExpenseOutbox(fileURL: OutboxFixture.tempURL(), sender: sender)
        let vm = makeVM(connected: true, sender: sender, outbox: outbox)
        await vm.save()
        #expect(outbox.items.map(\.id) == [vm.draftID])
        #expect(vm.isQueued)
    }

    @Test("A server refusal is NOT queued; it shows an error as before")
    func refusalIsNotQueued() async {
        let sender = ScriptedSender()
        sender.script = [AppError.permissionDenied]
        let outbox = ExpenseOutbox(fileURL: OutboxFixture.tempURL(), sender: sender)
        let vm = makeVM(connected: true, sender: sender, outbox: outbox)
        await vm.save()
        #expect(outbox.items.isEmpty)
        #expect(!vm.isSaved)
        #expect(vm.errorAlert != nil)
    }

    @Test("Online success: not queued, saved expense returned")
    func onlineSuccess() async {
        let sender = ScriptedSender()
        let outbox = ExpenseOutbox(fileURL: OutboxFixture.tempURL(), sender: sender)
        let vm = makeVM(connected: true, sender: sender, outbox: outbox)
        await vm.save()
        #expect(outbox.items.isEmpty)
        #expect(vm.savedExpense?.id == vm.draftID)
        #expect(!vm.isQueued)
    }

    @Test("Offline foreign currency is refused with a clear message, not queued")
    func offlineForeignCurrencyRefused() async {
        let sender = ScriptedSender()
        let outbox = ExpenseOutbox(fileURL: OutboxFixture.tempURL(), sender: sender)
        let vm = makeVM(connected: false, sender: sender, outbox: outbox)
        vm.expenseCurrency = "EUR"
        vm.convertedAmount = Decimal(string: "11.00")   // as if a rate had been fetched earlier
        vm.recomputeSplits()
        await vm.save()
        #expect(outbox.items.isEmpty)
        #expect(!vm.isSaved)
        #expect(vm.errorAlert?.message == "Needs a connection to convert currency.")
    }
}
