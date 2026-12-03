//
//  SpendingThisMonthCard.swift
//  xBill
//
//  Copyright © 2026 Vijay Goyal. All rights reserved.
//

import SwiftUI

/// SPEND-01: "This month" on Home. Taps through to My Spending.
struct SpendingThisMonthCard: View {
    let summary: SpendingSummary

    private var headline: String {
        guard !summary.thisMonth.isEmpty else { return "Nothing yet this month" }
        return "You spent " + summary.thisMonth.map { $0.total.formatted(currencyCode: $0.currency) }.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: AppSpacing.md) {
            Image(systemName: "chart.bar.fill")
                .xbillSymbol()
                .foregroundStyle(AppColors.primary)
                .frame(width: XBillIcon.categorySize, height: XBillIcon.categorySize)
            VStack(alignment: .leading, spacing: AppSpacing.xs) {
                Text("THIS MONTH")
                    .font(.appCaptionMedium)
                    .tracking(1.08)
                    .foregroundStyle(AppColors.textSecondary)
                Text(headline)
                    .font(.appTitle)
                    .foregroundStyle(AppColors.textPrimary)
                    .monospacedDigit()
                if let top = summary.topCategoryThisMonth {
                    Text("Mostly \(top.displayName)")
                        .font(.appCaption)
                        .foregroundStyle(AppColors.textSecondary)
                }
            }
            Spacer()
            Image(systemName: "chevron.right")
                .foregroundStyle(AppColors.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .xbillCard(padding: AppSpacing.md)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Shows your spending by month, category and group")
        .accessibilityIdentifier("xBill.home.spendingCard")
    }
}
