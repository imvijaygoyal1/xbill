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

    /// Review findings: a waiting item queued on a timeout while the phone still reads as online
    /// has no automatic trigger, so Retry must be offered on it too; and nothing is offered while
    /// that item's send is on the wire.
    @Test("Retry and Discard are offered in both states, and neither while sending")
    func actions() {
        #expect(XBillPendingExpenseRow.offersActions(isSending: false))
        #expect(!XBillPendingExpenseRow.offersActions(isSending: true))
    }
}
