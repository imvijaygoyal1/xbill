//
//  MySpendingView.swift
//  xBill
//
//  Copyright © 2026 Vijay Goyal. All rights reserved.
//

import SwiftUI
import Charts

/// SPEND-01: the user's own share, last 6 months. One chart per currency; currencies never mix.
struct MySpendingView: View {
    let summary: SpendingSummary
    let groupNames: [UUID: String]

    var body: some View {
        List {
            ForEach(summary.currencies.sorted(), id: \.self) { currency in
                Section("Last 6 months · \(currency)") {
                    Chart(summary.months) { month in
                        let total = month.totals.first { $0.currency == currency }?.total ?? .zero
                        BarMark(x: .value("Month", month.start, unit: .month),
                                y: .value("Spent", NSDecimalNumber(decimal: total).doubleValue))
                            .foregroundStyle(AppColors.primary)
                    }
                    .chartXAxis { AxisMarks(values: .stride(by: .month)) { _ in AxisValueLabel(format: .dateTime.month(.abbreviated)) } }
                    .frame(height: 180)
                    .accessibilityLabel("Monthly spending in \(currency)")
                }
            }
            categorySection("This month by category", summary.categoriesThisMonth)
            categorySection("Last month by category", summary.categoriesLastMonth)
            if !summary.groups.isEmpty {
                Section("By group · last 6 months") {
                    ForEach(summary.groups) { row in
                        LabeledContent(groupNames[row.groupID] ?? "Former group") {
                            Text(row.total.formatted(currencyCode: row.currency)).monospacedDigit()
                        }
                    }
                }
            }
            Section {
            } footer: {
                Text("Your share of each expense, not what you paid. Payments between members aren't counted as spending.")
            }
        }
        .navigationTitle("My Spending")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func categorySection(_ title: String, _ rows: [SpendingSummary.CategoryShare]) -> some View {
        if !rows.isEmpty {
            Section(title) {
                ForEach(rows) { row in
                    LabeledContent {
                        Text(row.total.formatted(currencyCode: row.currency)).monospacedDigit()
                    } label: {
                        Label(row.category.displayName, systemImage: row.category.systemImage)
                    }
                }
            }
        }
    }
}
