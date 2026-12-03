import Testing
@testable import xBill

@Suite("Pending expense row")
struct PendingExpenseRowTests {
    @Test("Waiting and failed read differently, and failed carries the reason")
    func statusText() {
        #expect(XBillPendingExpenseRow.statusText(for: .waiting) == "Waiting to send")
        #expect(XBillPendingExpenseRow.statusText(for: .failed("You're no longer in this group"))
                == "Couldn't send: You're no longer in this group")
    }
}
