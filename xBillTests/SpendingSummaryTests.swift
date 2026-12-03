import Foundation
import Testing
@testable import xBill

@Suite("Spending summary")
struct SpendingSummaryTests {
    let me = UUID(), other = UUID(), g1 = UUID(), g2 = UUID()

    var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/New_York")!
        return c
    }
    func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12, _ min: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }
    func expense(_ amount: String, group: UUID? = nil, currency: String = "USD",
                 category: Expense.Category = .food, payer: UUID? = nil, at: Date) -> Expense {
        Expense(id: UUID(), groupID: group ?? g1, title: "x", amount: Decimal(string: amount)!,
                currency: currency, payerID: payer ?? other, category: category, notes: nil,
                receiptURL: nil, originalAmount: nil, originalCurrency: nil,
                recurrence: .none, nextOccurrenceDate: nil, createdAt: at)
    }
    func split(_ e: Expense, _ user: UUID, _ amount: String) -> Split {
        Split(id: UUID(), expenseID: e.id, userID: user, amount: Decimal(string: amount)!)
    }

    @Test("Your share is your split, not the expense total and not what you paid")
    func usesMySplitNotPaid() {
        let e = expense("90.00", payer: me, at: date(2026, 12, 2))
        let s = SpendingSummary.make(expenses: [e], splits: [split(e, me, "30.00"), split(e, other, "60.00")],
                                     userID: me, now: date(2026, 12, 15), calendar: calendar)
        #expect(s.thisMonth == [.init(currency: "USD", total: Decimal(string: "30.00")!)])
    }

    @Test("An expense you have no split in contributes nothing")
    func notInExpense() {
        let e = expense("50.00", at: date(2026, 12, 2))
        let s = SpendingSummary.make(expenses: [e], splits: [split(e, other, "50.00")],
                                     userID: me, now: date(2026, 12, 15), calendar: calendar)
        #expect(s.thisMonth.isEmpty)
        #expect(s.isEmpty)
    }

    @Test("A split whose expense isn't loaded is ignored")
    func orphanSplitIgnored() {
        let loaded = expense("10.00", at: date(2026, 12, 2))
        let notLoaded = expense("99.00", at: date(2026, 12, 2))
        let s = SpendingSummary.make(expenses: [loaded],
                                     splits: [split(loaded, me, "10.00"), split(notLoaded, me, "99.00")],
                                     userID: me, now: date(2026, 12, 15), calendar: calendar)
        #expect(s.thisMonth.first?.total == Decimal(string: "10.00"))
    }

    @Test("Month boundary uses the calendar's time zone")
    func monthBoundaryUsesCalendarTimeZone() {
        let lateJan = expense("5.00", at: date(2026, 1, 31, 23, 30))   // 04:30 UTC on 1 Feb
        let s = SpendingSummary.make(expenses: [lateJan], splits: [split(lateJan, me, "5.00")],
                                     userID: me, now: date(2026, 2, 10), calendar: calendar)
        #expect(s.thisMonth.isEmpty, "belongs to January locally")
        #expect(s.categoriesLastMonth.map(\.total) == [Decimal(string: "5.00")!])
    }

    @Test("Currencies are never added together")
    func mixedCurrencies() {
        let usd = expense("10.00", currency: "USD", at: date(2026, 12, 2))
        let inr = expense("500.00", group: g2, currency: "INR", at: date(2026, 12, 3))
        let s = SpendingSummary.make(expenses: [usd, inr],
                                     splits: [split(usd, me, "10.00"), split(inr, me, "500.00")],
                                     userID: me, now: date(2026, 12, 15), calendar: calendar)
        #expect(Set(s.thisMonth) == [.init(currency: "USD", total: 10), .init(currency: "INR", total: 500)])
        #expect(s.currencies.sorted() == ["INR", "USD"])
    }

    @Test("Six months, oldest first, zero months included, older months excluded")
    func sixMonthWindow() {
        let old = expense("7.00", at: date(2026, 5, 31))       // outside: window is Jul–Dec
        let jul = expense("3.00", at: date(2026, 7, 1, 0, 5))
        let s = SpendingSummary.make(expenses: [old, jul],
                                     splits: [split(old, me, "7.00"), split(jul, me, "3.00")],
                                     userID: me, now: date(2026, 12, 15), calendar: calendar)
        #expect(s.months.count == 6)
        #expect(s.months.first?.start == date(2026, 7, 1, 0, 0))
        #expect(s.months.first?.totals == [.init(currency: "USD", total: 3)])
        #expect(s.months[1].totals.isEmpty)
        #expect(s.groups.map(\.total) == [3], "group totals use the same 6-month window")
    }

    @Test("The window starts at the first of the month five months back, local time")
    func windowStart() {
        #expect(SpendingSummary.windowStart(now: date(2026, 12, 15), calendar: calendar) == date(2026, 7, 1, 0, 0))
        #expect(SpendingSummary.windowStart(now: date(2026, 3, 1, 0, 5), calendar: calendar) == date(2025, 10, 1, 0, 0))
    }

    @Test("Top category is this month's largest share")
    func topCategory() {
        let food = expense("20.00", category: .food, at: date(2026, 12, 2))
        let taxi = expense("35.00", category: .transport, at: date(2026, 12, 3))
        let s = SpendingSummary.make(expenses: [food, taxi],
                                     splits: [split(food, me, "20.00"), split(taxi, me, "35.00")],
                                     userID: me, now: date(2026, 12, 15), calendar: calendar)
        #expect(s.topCategoryThisMonth == .transport)
        #expect(s.categoriesThisMonth.first?.category == .transport)
    }
}
