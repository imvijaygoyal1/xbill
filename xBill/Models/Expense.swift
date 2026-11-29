//
//  Expense.swift
//  xBill
//
//  Copyright © 2026 Vijay Goyal. All rights reserved.
//

import Foundation

// MARK: - Expense

struct Expense: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let groupID: UUID
    var title: String
    var amount: Decimal
    var currency: String
    var payerID: UUID?
    var category: Category
    var notes: String?
    var receiptURL: URL?
    var originalAmount: Decimal?
    var originalCurrency: String?
    var recurrence: Recurrence
    var nextOccurrenceDate: Date?
    let createdAt: Date

    /// Optimistic-concurrency token, sent back as `p_expected_updated_at`.
    ///
    /// **A `String`, deliberately — never a `Date`.** `timestamptz` is microsecond precision and
    /// `Date` is a `Double`; decoding and re-encoding rounds the value, and the server comparison
    /// would then fail against a row nobody had touched. The client has no reason to interpret
    /// this: it is a version tag that happens to look like a time. See `ExpenseTokenTests`.
    ///
    /// Optional because `CacheService` holds entries written before this key existed.
    var updatedAt: String? = nil

    /// Who last edited the row, so a conflict can name them. Nil for rows predating migration 051.
    var updatedBy: UUID? = nil

    /// Whether the UI should surface who recorded this expense.
    ///
    /// True only when someone recorded it on another member's behalf. Deliberately false when the
    /// payer recorded their own — the ordinary case — so the label reads as an exception rather
    /// than as noise on every row, and false for rows predating migration 055 where `createdBy`
    /// is nil. A computed property rather than an inline condition in the view so the rule is
    /// testable without driving SwiftUI.
    var wasRecordedBySomeoneElse: Bool {
        guard let createdBy else { return false }
        return createdBy != payerID
    }

    /// EDIT-04: whether the server will let `userID` edit or delete this row. Mirrors the live
    /// RLS on `expenses` (migration 055): UPDATE and DELETE require `auth.uid() = paid_by OR
    /// auth.uid() = created_by`. Legacy rows have a nil `createdBy`, so only the payer may.
    /// Offering Edit to anyone else is offering an action that can only fail.
    func canBeModified(by userID: UUID) -> Bool {
        payerID == userID || createdBy == userID
    }

    /// Who *recorded* the expense, which may differ from `payerID` — the bookkeeper flow, where one
    /// member enters an expense somebody else paid for (migration 055).
    ///
    /// Nil for rows predating 055, and deliberately never backfilled: authorisation falls back to
    /// `paid_by` for those, so legacy rows behave exactly as they always did. Optional for the same
    /// reason `updatedAt` is — `CacheService` holds entries written before the key existed, and a
    /// non-optional would fail to decode every one of them.
    var createdBy: UUID? = nil

    // MARK: - Category

    enum Category: String, Codable, CaseIterable, Sendable {
        case food          = "food"
        case transport     = "transport"
        case accommodation = "accommodation"
        case entertainment = "entertainment"
        case utilities     = "utilities"
        case shopping      = "shopping"
        case health        = "health"
        case other         = "other"

        // L-01: Graceful fallback for unknown future DB values.
        // Without this, a new category added in a future migration would cause
        // the entire Expense to fail to decode rather than gracefully falling back.
        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            self = Self(rawValue: raw) ?? .other
        }

        var displayName: String {
            switch self {
            case .food:          return "Food & Drink"
            case .transport:     return "Transport"
            case .accommodation: return "Accommodation"
            case .entertainment: return "Entertainment"
            case .utilities:     return "Utilities"
            case .shopping:      return "Shopping"
            case .health:        return "Health"
            case .other:         return "Other"
            }
        }

        var systemImage: String {
            switch self {
            case .food:          return "fork.knife"
            case .transport:     return "car.fill"
            // Not `house.fill` — that is the Home tab's symbol, and one glyph must not mean two
            // things. `bed.double.fill` is also more precise: accommodation is lodging, not home.
            case .accommodation: return "bed.double.fill"
            case .entertainment: return "film.fill"
            case .utilities:     return "bolt.fill"
            case .shopping:      return "bag.fill"
            // Not `heart.fill` — everywhere else in iOS that reads as "favourite".
            case .health:        return "cross.case.fill"
            // Free-standing, matching the other seven. `ellipsis.circle.fill` was the only
            // circle-enclosed glyph in the set and read as a different icon system.
            case .other:         return "tag.fill"
            }
        }
    }

    // MARK: - Recurrence

    enum Recurrence: String, Codable, CaseIterable, Equatable, Sendable {
        case none    = "none"
        case weekly  = "weekly"
        case monthly = "monthly"
        case yearly  = "yearly"

        // L-01: Graceful fallback for unknown future DB values.
        // Without this, a new recurrence cadence added in a future migration would cause
        // the entire Expense to fail to decode rather than gracefully falling back.
        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            self = Self(rawValue: raw) ?? .none
        }

        var displayName: String {
            switch self {
            case .none:    return "Does not repeat"
            case .weekly:  return "Weekly"
            case .monthly: return "Monthly"
            case .yearly:  return "Yearly"
            }
        }

        var shortLabel: String {
            switch self {
            case .none:    return ""
            case .weekly:  return "Weekly"
            case .monthly: return "Monthly"
            case .yearly:  return "Yearly"
            }
        }

        func nextDate(from date: Date) -> Date? {
            let cal = Calendar.current
            switch self {
            case .none:    return nil  // Non-recurring; no next date exists.
            case .weekly:  return cal.date(byAdding: .weekOfYear, value: 1, to: date) ?? date
            case .monthly: return cal.date(byAdding: .month,      value: 1, to: date) ?? date
            case .yearly:  return cal.date(byAdding: .year,       value: 1, to: date) ?? date
            }
        }
    }

    // MARK: - Coding Keys

    enum CodingKeys: String, CodingKey {
        case id
        case groupID    = "group_id"
        case title
        case amount
        case currency
        case payerID    = "paid_by"
        case category
        case notes
        case receiptURL           = "receipt_url"
        case originalAmount       = "original_amount"
        case originalCurrency     = "original_currency"
        case recurrence
        case nextOccurrenceDate   = "next_occurrence_date"
        case createdAt            = "created_at"
        case updatedAt            = "updated_at"
        case updatedBy            = "updated_by"
        case createdBy            = "created_by"
    }
}
