//
//  ActivityView.swift
//  xBill
//
//  Copyright © 2026 Vijay Goyal. All rights reserved.
//

import SwiftUI

struct ActivityView: View {
    @Bindable var vm: ActivityViewModel
    @State private var selectedItem: NotificationItem?
    @State private var selectedFilter = ActivityFilter.all

    private enum ActivityFilter: Hashable {
        case all
        case unread
    }

    var body: some View {
        NavigationStack {
            Group {
                if vm.isLoading && vm.items.isEmpty {
                    loadingState
                } else if vm.items.isEmpty {
                    emptyState
                } else {
                    activityList
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .toolbarBackground(AppColors.background, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .task { await vm.load() }
            .refreshable { await vm.load() }
            // LIVE-03: a notification written by another member's action appears without a pull.
            .task(id: AuthService.shared.currentUserID) {
                guard let userID = AuthService.shared.currentUserID else { return }
                await LiveUpdates.run(label: "activity") {
                    try await LiveUpdates.changes(topicPrefix: "activity-\(userID.uuidString)",
                                                  watching: LiveUpdates.activity(userID: userID))
                } onChange: {
                    await vm.load()
                }
            }
            // .onAppear is intentionally omitted: .task already loads and sets unreadCount.
            // A separate .onAppear { refreshUnreadCount() } would trigger a second load
            // on first appear and a stale count refresh on every subsequent tab switch.
            .sheet(item: $selectedItem) { item in
                NotificationDetailSheet(
                    item: currentItem(for: item) ?? item,
                    isUnread: !(currentItem(for: item)?.isRead ?? item.isRead),
                    markRead: {
                        vm.markRead(item)
                        selectedItem = currentItem(for: item)
                    },
                    markUnread: {
                        vm.markUnread(item)
                        selectedItem = currentItem(for: item)
                    },
                    delete: {
                        vm.delete(item)
                        selectedItem = nil
                    }
                )
            }
        }
        .errorAlert(item: $vm.errorAlert)
    }

    // MARK: - Grouped list

    /// Locale-independent ISO-8601 date formatter used as a grouping key.
    /// Declared as a static let so it is created once for the lifetime of the app
    /// rather than on every SwiftUI evaluation pass of `groupedItems`.
    private static let groupKeyFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale     = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private var groupedItems: [(header: String, items: [NotificationItem])] {
        let calendar      = Calendar.current
        let keyFormatter  = ActivityView.groupKeyFormatter
        // Group by locale-independent key to avoid non-deterministic section order.
        let source = selectedFilter == .unread ? vm.items.filter { !$0.isRead } : vm.items
        let grouped = Dictionary(grouping: source) { item -> String in
            if calendar.isDateInToday(item.createdAt)     { return "0-TODAY" }
            if calendar.isDateInYesterday(item.createdAt) { return "1-YESTERDAY" }
            return "2-\(keyFormatter.string(from: item.createdAt))"
        }
        // Map the internal key to a display header string.
        func displayHeader(for key: String) -> String {
            if key == "0-TODAY"     { return "TODAY" }
            if key == "1-YESTERDAY" { return "YESTERDAY" }
            // Extract date from "2-yyyy-MM-dd"
            let datePart = String(key.dropFirst(2))
            if let date = keyFormatter.date(from: datePart) {
                return date.formatted(date: .abbreviated, time: .omitted).uppercased()
            }
            return datePart
        }
        return grouped
            .map { (header: displayHeader(for: $0.key), items: $0.value.sorted { $0.createdAt > $1.createdAt }) }
            .sorted { $0.items.first?.createdAt ?? .distantPast > $1.items.first?.createdAt ?? .distantPast }
    }

    private var loadingState: some View {
        XBillScreenContainer(mode: .fixed) {
            notificationsHeader
            Spacer()
            LoadingOverlay(message: "Loading activity…")
            Spacer()
        }
    }

    private var emptyState: some View {
        XBillScreenContainer(mode: .fixed, contentSpacing: AppSpacing.xl) {
            notificationsHeader
            Spacer()
            XBillEmptyState(
                icon: "bell.fill",
                title: "No Activity Yet",
                message: "Recent expenses and settlement updates across your groups will appear here.",
                illustration: .notifications,
                illustrationAccessibilityLabel: "No notifications"
            )
            Spacer()
        }
    }

    private var activityList: some View {
        XBillScrollView(spacing: AppSpacing.xl) {
            notificationsHeader
            XBillSegmentedControl(
                options: [(ActivityFilter.all, "All"), (ActivityFilter.unread, "Unread")],
                selection: $selectedFilter
            )
            .accessibilityIdentifier("xBill.activity.filterControl")

            if selectedFilter == .unread && groupedItems.isEmpty {
                XBillEmptyState(
                    icon: "checkmark.circle.fill",
                    title: "All Caught Up",
                    message: "Unread activity will appear here."
                )
            } else {
                ForEach(groupedItems, id: \.header) { section in
                    VStack(alignment: .leading, spacing: AppSpacing.md) {
                        XBillSectionHeader(section.header)
                        ForEach(section.items) { item in
                            notificationButton(for: item)
                        }
                    }
                }
            }
        }
        .background(AppColors.background.ignoresSafeArea())
    }

    private var notificationsHeader: some View {
        XBillPageHeader(title: "Recent Activity") {
            if vm.hasUnread {
                Button {
                    HapticManager.selection()
                    vm.markAllRead()
                } label: {
                    Text("Mark All Read")
                        .font(.appCaptionMedium)
                        .foregroundStyle(AppColors.primary)
                        .frame(minHeight: AppSpacing.tapTarget)
                }
                .accessibilityIdentifier("xBill.activity.markAllReadButton")
            }
        }
        .padding(.horizontal, -AppSpacing.lg)
    }

    private func notificationButton(for item: NotificationItem) -> some View {
        Button {
            HapticManager.selection()
            vm.markRead(item)
            selectedItem = currentItem(for: item) ?? item
        } label: {
            XBillNotificationRow(
                item: item,
                isUnread: !item.isRead,
                showsChevron: true
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("xBill.activity.item.\(item.id.uuidString)")
        .accessibilityHint("Opens activity details")
        .contextMenu {
            if item.isRead {
                Button {
                    vm.markUnread(item)
                } label: {
                    Label("Mark Unread", systemImage: "envelope.badge")
                }
            } else {
                Button {
                    vm.markRead(item)
                } label: {
                    Label("Mark Read", systemImage: "envelope.open")
                }
            }

            Button(role: .destructive) {
                vm.delete(item)
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            readStateSwipeButton(for: item)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button(role: .destructive) {
                vm.delete(item)
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    @ViewBuilder
    private func readStateSwipeButton(for item: NotificationItem) -> some View {
        if item.isRead {
            Button {
                vm.markUnread(item)
            } label: {
                Label("Mark Unread", systemImage: "envelope.badge")
            }
            .tint(AppColors.primary)
        } else {
            Button {
                vm.markRead(item)
            } label: {
                Label("Mark Read", systemImage: "envelope.open")
            }
            .tint(AppColors.success)
        }
    }

    private func currentItem(for item: NotificationItem) -> NotificationItem? {
        vm.items.first { $0.id == item.id }
    }
}

private struct NotificationDetailSheet: View {
    let item: NotificationItem
    let isUnread: Bool
    let markRead: () -> Void
    let markUnread: () -> Void
    let delete: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            XBillScreenContainer(
                horizontalPadding: AppSpacing.lg,
                contentSpacing: AppSpacing.xl,
                bottomPadding: AppSpacing.xl
            ) {
                XBillPageHeader(
                    title: "Recent Activity",
                    subtitle: item.createdAt.formatted(date: .abbreviated, time: .shortened),
                    showsBackButton: true,
                    backAction: { dismiss() }
                )
                .padding(.horizontal, -AppSpacing.lg)

                XBillNotificationRow(item: item, isUnread: isUnread)

                detailSection

                VStack(spacing: AppSpacing.md) {
                    if isUnread {
                        XBillPrimaryButton(title: "Mark Read", icon: "envelope.open") {
                            markRead()
                        }
                    } else {
                        XBillSecondaryButton(title: "Mark Unread", icon: "envelope.badge") {
                            markUnread()
                        }
                    }

                    XBillSecondaryButton(title: "Delete Item", icon: "trash") {
                        delete()
                    }
                }
            }
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    private var detailSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.md) {
            XBillSectionHeader("Details")
            VStack(alignment: .leading, spacing: AppSpacing.md) {
                detailRow("Title", item.title)
                Divider().overlay(AppColors.border)
                detailRow("Context", item.subtitle)
                Divider().overlay(AppColors.border)
                detailRow("Amount", item.amount.formatted(currencyCode: item.currency))
                Divider().overlay(AppColors.border)
                detailRow("Status", isUnread ? "Unread" : "Read")
            }
            .xbillCard()
        }
    }

    private func detailRow(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: AppSpacing.md) {
            Text(title)
                .font(.appCaptionMedium)
                .foregroundStyle(AppColors.textSecondary)
            Spacer(minLength: AppSpacing.md)
            Text(value)
                .font(.appBody)
                .foregroundStyle(AppColors.textPrimary)
                .multilineTextAlignment(.trailing)
        }
    }
}

#Preview("Activity") {
    ActivityView(vm: ActivityViewModel())
}

#Preview("Activity Dark") {
    ActivityView(vm: ActivityViewModel())
        .preferredColorScheme(.dark)
}
