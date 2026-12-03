//
//  XBillPendingExpenseRow.swift
//  xBill
//

import SwiftUI

/// OFFLINE-01: an expense saved without a connection. Not tappable into detail, because the
/// server doesn't have it yet.
struct XBillPendingExpenseRow: View {
    let item: PendingExpense

    static func statusText(for state: PendingExpense.State) -> String {
        switch state {
        case .waiting:             return "Waiting to send"
        case .failed(let reason):  return "Couldn't send: \(reason)"
        }
    }

    /// Retry and Discard in both states: a waiting item queued on a timeout while the phone still
    /// reads as online has no automatic trigger. Neither while its send is on the wire.
    static func offersActions(isSending: Bool) -> Bool { !isSending }

    private var isFailed: Bool { if case .failed = item.state { true } else { false } }

    var body: some View {
        HStack(spacing: AppSpacing.md) {
            CategoryIconView(category: item.category, size: XBillIcon.categorySize)
            VStack(alignment: .leading, spacing: AppSpacing.xs) {
                Text(item.title)
                    .font(.appTitle)
                    .foregroundStyle(AppColors.textPrimary)
                    .lineLimit(1)
                Label(Self.statusText(for: item.state),
                      systemImage: isFailed ? "exclamationmark.triangle.fill" : "icloud.and.arrow.up")
                    .font(.appCaption)
                    .foregroundStyle(isFailed ? AppColors.error : AppColors.textSecondary)
                    .lineLimit(2)
            }
            Spacer()
            Text((item.decimalAmount ?? .zero).formatted(currencyCode: item.currency))
                .font(.appAmountSm)
                .foregroundStyle(AppColors.textSecondary)
                .monospacedDigit()
        }
        .frame(minHeight: AppSpacing.tapTarget)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(item.title), \((item.decimalAmount ?? .zero).formatted(currencyCode: item.currency)), \(Self.statusText(for: item.state))")
        .accessibilityIdentifier("xBill.pendingExpenseRow.\(item.title)")
    }
}
