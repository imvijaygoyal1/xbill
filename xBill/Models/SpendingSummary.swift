//
//  SpendingSummary.swift
//  xBill
//
//  Copyright © 2026 Vijay Goyal. All rights reserved.
//

import Foundation

/// SPEND-01: what the user spent, meaning their own split on each expense. Payments between
/// members (settlements) aren't expenses, so they never appear. Totals are per currency and
/// never converted.
struct SpendingSummary: Equatable, Sendable {
    struct Amount: Equatable, Hashable, Sendable, Identifiable {
        let currency: String; let total: Decimal
        var id: String { currency }
    }
    struct Month: Equatable, Sendable, Identifiable {
        let start: Date; let totals: [Amount]
        var id: Date { start }
    }
    struct CategoryShare: Equatable, Sendable, Identifiable {
        let category: Expense.Category; let currency: String; let total: Decimal
        var id: String { "\(category.rawValue)-\(currency)" }
    }
    struct GroupShare: Equatable, Sendable, Identifiable {
        let groupID: UUID; let currency: String; let total: Decimal
        var id: String { "\(groupID)-\(currency)" }
    }

    let thisMonth: [Amount]
    let topCategoryThisMonth: Expense.Category?
    let months: [Month]
    let categoriesThisMonth: [CategoryShare]
    let categoriesLastMonth: [CategoryShare]
    let groups: [GroupShare]

    var currencies: [String] { Array(Set(months.flatMap { $0.totals.map(\.currency) })) }
    var isEmpty: Bool { months.allSatisfy { $0.totals.isEmpty } }

    /// First instant of the oldest month shown: the start of the month five months before `now`'s.
    /// The splits request is bounded to this, so it never reaches PostgREST's row cap.
    static func windowStart(now: Date, calendar: Calendar) -> Date {
        let current = calendar.dateInterval(of: .month, for: now)!.start
        return calendar.date(byAdding: .month, value: -5, to: current)!
    }

    static func make(expenses: [Expense], splits: [Split], userID: UUID,
                     now: Date, calendar: Calendar) -> SpendingSummary {
        let byID = Dictionary(expenses.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let shares: [(expense: Expense, amount: Decimal)] = splits
            .filter { $0.userID == userID }
            .compactMap { split in byID[split.expenseID].map { ($0, split.amount) } }

        func monthStart(_ date: Date) -> Date { calendar.dateInterval(of: .month, for: date)!.start }
        let current = monthStart(now)
        let starts = (0..<6).reversed().map { calendar.date(byAdding: .month, value: -$0, to: current)! }
        let previous = starts[4]
        let windowStart = starts[0]

        func amounts(_ items: [(expense: Expense, amount: Decimal)]) -> [Amount] {
            Dictionary(grouping: items, by: \.expense.currency)
                .map { Amount(currency: $0.key, total: $0.value.reduce(.zero) { $0 + $1.amount }) }
                .sorted { $0.total > $1.total }
        }
        func categories(_ items: [(expense: Expense, amount: Decimal)]) -> [CategoryShare] {
            Dictionary(grouping: items) { "\($0.expense.category.rawValue)|\($0.expense.currency)" }
                .compactMap { _, rows in
                    guard let first = rows.first else { return nil }
                    return CategoryShare(category: first.expense.category, currency: first.expense.currency,
                                         total: rows.reduce(.zero) { $0 + $1.amount })
                }
                .sorted { $0.total > $1.total }
        }

        let inWindow = shares.filter { monthStart($0.expense.createdAt) >= windowStart }
        let byMonth = Dictionary(grouping: inWindow) { monthStart($0.expense.createdAt) }
        let thisMonthRows = byMonth[current] ?? []

        let groupShares = Dictionary(grouping: inWindow) { "\($0.expense.groupID)|\($0.expense.currency)" }
            .compactMap { _, rows -> GroupShare? in
                guard let first = rows.first else { return nil }
                return GroupShare(groupID: first.expense.groupID, currency: first.expense.currency,
                                  total: rows.reduce(.zero) { $0 + $1.amount })
            }
            .sorted { $0.total > $1.total }

        let thisMonthCategories = categories(thisMonthRows)
        return SpendingSummary(
            thisMonth: amounts(thisMonthRows),
            topCategoryThisMonth: thisMonthCategories.first?.category,
            months: starts.map { Month(start: $0, totals: amounts(byMonth[$0] ?? [])) },
            categoriesThisMonth: thisMonthCategories,
            categoriesLastMonth: categories(byMonth[previous] ?? []),
            groups: groupShares)
    }
}
