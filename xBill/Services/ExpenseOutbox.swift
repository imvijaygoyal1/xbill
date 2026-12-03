//
//  ExpenseOutbox.swift
//  xBill
//
//  Copyright © 2026 Vijay Goyal. All rights reserved.
//

import Foundation
import Observation

/// What the outbox needs to send an item. `ExpenseService` already has both methods.
protocol ExpenseOutboxSending: AnyObject, Sendable {
    func createExpense(
        groupID: UUID, title: String, amount: Decimal, currency: String, payerID: UUID,
        category: Expense.Category, notes: String?, splits: [SplitInput],
        originalAmount: Decimal?, originalCurrency: String?,
        recurrence: Expense.Recurrence, nextOccurrenceDate: Date?,
        clientID: UUID
    ) async throws -> Expense
    func notifyExpenseAdded(expenseID: UUID) async
}

extension ExpenseService: ExpenseOutboxSending {}

/// An expense saved without a connection, waiting to be sent.
///
/// `id` is the add sheet's `draftID`, sent as `p_id`. Migration 062 returns the existing row on a
/// replay, so a send whose reply was lost cannot create a duplicate.
struct PendingExpense: Codable, Identifiable, Equatable, Sendable {
    enum State: Codable, Equatable, Sendable {
        case waiting
        case failed(String)
    }

    struct Share: Codable, Equatable, Sendable {
        let userID: UUID
        /// Decimal string, never a Double.
        let amount: String
    }

    let id: UUID
    let ownerID: UUID
    let groupID: UUID
    let title: String
    /// Decimal string, never a Double (`reference_decimal_double_boundary`).
    let amount: String
    let currency: String
    let payerID: UUID
    let category: Expense.Category
    let notes: String?
    let splits: [Share]
    let recurrence: Expense.Recurrence
    let nextOccurrenceDate: Date?
    let createdAt: Date
    var state: State

    private static let posix = Locale(identifier: "en_US_POSIX")

    var decimalAmount: Decimal? { Decimal(string: amount, locale: Self.posix) }

    /// Nil if any stored amount fails to parse. The item is then marked failed, never sent wrong.
    func splitInputs() -> [SplitInput]? {
        var result: [SplitInput] = []
        for share in splits {
            guard let value = Decimal(string: share.amount, locale: Self.posix) else { return nil }
            var input = SplitInput(userID: share.userID, displayName: "")
            input.amount = value
            input.isIncluded = true
            result.append(input)
        }
        return result
    }
}

@Observable
@MainActor
final class ExpenseOutbox {
    static let shared = ExpenseOutbox(fileURL: ExpenseOutbox.defaultFileURL, sender: ExpenseService.shared)

    static var defaultFileURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("expense-outbox.json")
    }

    private(set) var items: [PendingExpense] = []
    /// Goes up by one on every successful send. Screens watch it and reload.
    private(set) var sentCount = 0
    /// The item whose send is on the wire right now. It cannot be discarded until the send
    /// settles: the server may already have committed it and told the group.
    private(set) var sendingID: UUID?

    @ObservationIgnored let fileURL: URL
    @ObservationIgnored let sender: any ExpenseOutboxSending
    @ObservationIgnored var isFlushing = false

    init(fileURL: URL, sender: any ExpenseOutboxSending) {
        self.fileURL = fileURL
        self.sender = sender
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode([PendingExpense].self, from: data) {
            items = decoded
        }
    }

    func enqueue(_ item: PendingExpense) {
        items.removeAll { $0.id == item.id }
        items.append(item)
        persist()
    }

    func items(groupID: UUID, ownerID: UUID) -> [PendingExpense] {
        items.filter { $0.groupID == groupID && $0.ownerID == ownerID }
             .sorted { $0.createdAt < $1.createdAt }
    }

    func count(ownerID: UUID) -> Int { items.filter { $0.ownerID == ownerID }.count }

    func discard(id: UUID) {
        guard id != sendingID else { return }
        items.removeAll { $0.id == id }
        persist()
    }

    func discardAll(ownerID: UUID) {
        items.removeAll { $0.ownerID == ownerID }
        persist()
    }

    /// Sends this user's waiting items, oldest first, one at a time. Stops at the first network
    /// failure (still offline). A server refusal marks that item failed and moves on.
    func flush(ownerID: UUID) async {
        guard !isFlushing else { return }
        isFlushing = true
        defer { isFlushing = false }

        let queue = items
            .filter { $0.ownerID == ownerID && $0.state == .waiting }
            .sorted { $0.createdAt < $1.createdAt }

        for item in queue {
            guard items.contains(where: { $0.id == item.id }) else { continue } // discarded meanwhile
            guard let amount = item.decimalAmount, let splits = item.splitInputs() else {
                mark(item.id, .failed("This expense couldn't be read. Discard it and add it again."))
                continue
            }
            sendingID = item.id
            let result: Result<Expense, Error>
            do {
                result = .success(try await sender.createExpense(
                    groupID: item.groupID, title: item.title, amount: amount, currency: item.currency,
                    payerID: item.payerID, category: item.category, notes: item.notes, splits: splits,
                    originalAmount: nil, originalCurrency: nil,
                    recurrence: item.recurrence, nextOccurrenceDate: item.nextOccurrenceDate,
                    clientID: item.id))
            } catch {
                result = .failure(error)
            }
            sendingID = nil

            switch result {
            case .success(let expense):
                items.removeAll { $0.id == item.id }
                persist()
                sentCount += 1
                await sender.notifyExpenseAdded(expenseID: expense.id)
            case .failure(let error) where Self.isNetworkError(error):
                return
            case .failure(let error):
                guard !AppError.isSilent(error) else { return }
                mark(item.id, .failed(error.localizedDescription))
            }
        }
    }

    func retry(id: UUID, ownerID: UUID) async {
        mark(id, .waiting)
        await flush(ownerID: ownerID)
    }

    /// No-op if the item was discarded while a send was in flight.
    private func mark(_ id: UUID, _ state: PendingExpense.State) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].state = state
        persist()
    }

    /// The failures that mean "no connection", not "the server said no".
    nonisolated static func isNetworkError(_ error: Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .notConnectedToInternet, .timedOut, .networkConnectionLost, .cannotFindHost,
             .cannotConnectToHost, .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff:
            return true
        default:
            return false
        }
    }

    func persist() {
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(items)
            try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            AppDiagnostics.log(.balance, "ExpenseOutbox.persist.failed", [("error", AppDiagnostics.describe(error))])
        }
    }
}
