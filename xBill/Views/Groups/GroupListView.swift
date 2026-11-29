//
//  GroupListView.swift
//  xBill
//
//  Copyright © 2026 Vijay Goyal. All rights reserved.
//

import SwiftUI

struct GroupListView: View {
    @Bindable var vm: HomeViewModel
    @State private var showCreateGroup = false
    @State private var showArchived = false
    @State private var searchText = ""
    private let opensCreatedGroupAfterCreate: Bool

    init(
        vm: HomeViewModel,
        presentsCreateGroupOnAppear: Bool = false,
        opensCreatedGroupAfterCreate: Bool = false
    ) {
        self.vm = vm
        self.opensCreatedGroupAfterCreate = opensCreatedGroupAfterCreate
        _showCreateGroup = State(initialValue: presentsCreateGroupOnAppear)
    }

    private var filteredGroups: [BillGroup] {
        filter(vm.groups)
    }

    private var filteredArchivedGroups: [BillGroup] {
        filter(vm.archivedGroups)
    }

    private func filter(_ groups: [BillGroup]) -> [BillGroup] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return groups }
        return groups.filter {
            $0.name.lowercased().contains(q) ||
            $0.currency.lowercased().contains(q)
        }
    }

    var body: some View {
        NavigationStack(path: $vm.groupsNavigationPath) {
            Group {
                if vm.isLoading && vm.groups.isEmpty && vm.archivedGroups.isEmpty {
                    LoadingOverlay(message: "Loading groups…")
                } else if vm.groups.isEmpty && vm.archivedGroups.isEmpty {
                    XBillScreenContainer(
            contentSpacing: AppSpacing.xl,
            // UI-02, same as Add Friend: the default reserves 88pt to clear a floating action
            // button, and Groups has none — its create control is a header button. Less visible
            // here only because the list is usually long enough to hide the dead space.
            bottomPadding: AppSpacing.xl) {
                        groupsHeader
                        EmptyStateView(
                            icon: "person.3.fill",
                            title: "No Groups Yet",
                            message: "Create a group to start splitting expenses with friends.",
                            actionLabel: "Create Group",
                            action: { showCreateGroup = true },
                            illustration: .groups
                        )
                    }
                } else {
                    groupList
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .toolbarBackground(AppColors.background, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .sheet(isPresented: $showCreateGroup) {
                CreateGroupView(
                    onCreated: { newGroup in
                        vm.groups.append(newGroup)
                        SpotlightService.indexGroups(vm.groups)
                        if opensCreatedGroupAfterCreate {
                            vm.groupsNavigationPath = NavigationPath()
                            vm.groupsNavigationPath.append(newGroup)
                        }
                    },
                    inviterName: vm.currentUser?.displayName ?? "Someone"
                )
            }
            .refreshable {
                await vm.refresh()
                await vm.loadArchivedGroups()
            }
            .task {
                await vm.loadArchivedGroups()
            }
        }
        .errorAlert(item: $vm.errorAlert)
    }

    private var groupList: some View {
        XBillScrollView(spacing: AppSpacing.xl) {
            groupsHeader
            XBillSearchBar(
                placeholder: "Search groups",
                text: $searchText,
                accessibilityIdentifier: "xBill.groups.searchField"
            )

            if !searchText.isEmpty && filteredGroups.isEmpty && filteredArchivedGroups.isEmpty {
                ContentUnavailableView(
                    "No Results",
                    systemImage: "magnifyingglass",
                    description: Text("No groups match \"\(searchText)\"")
                )
            }

            if !filteredGroups.isEmpty {
                VStack(alignment: .leading, spacing: AppSpacing.md) {
                    XBillSectionHeader("Active Groups", subtitle: groupCountText(filteredGroups.count))
                    ForEach(filteredGroups) { group in
                        NavigationLink(value: group) { groupRow(group, isArchived: false) }
                            .buttonStyle(.plain)
                            // The row spans the full width but its content does not: the gap
                            // between the title block and the trailing balance had no hit region,
                            // so a tap landing there did nothing. XCUITest taps element *centres*,
                            // which is exactly that gap — this is why
                            // `testArchiveUnarchiveRegression` began failing intermittently with
                            // "Group detail should open".
                            .contentShape(Rectangle())
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("\(group.name) group, active, \(group.currency)")
                            .accessibilityIdentifier("xBill.group.active.\(group.id.uuidString)")
                    }
                }
            }

            if !filteredArchivedGroups.isEmpty {
                VStack(alignment: .leading, spacing: AppSpacing.md) {
                    Button {
                        withAnimation { showArchived.toggle() }
                    } label: {
                        XBillArchivedRow(
                            icon: "archivebox.fill",
                            title: "Archived",
                            subtitle: groupCountText(filteredArchivedGroups.count),
                            isExpanded: showArchived
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("xBill.groups.archivedSectionButton")

                    if showArchived {
                        ForEach(filteredArchivedGroups) { group in
                            NavigationLink(value: group) { groupRow(group, isArchived: true) }
                                .buttonStyle(.plain)
                                // Same as the active row above.
                                .contentShape(Rectangle())
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel("\(group.name) group, archived, \(group.currency)")
                                .accessibilityIdentifier("xBill.group.archived.\(group.id.uuidString)")
                                .contextMenu {
                                    Button {
                                        Task { await vm.unarchiveGroup(group) }
                                    } label: {
                                        Label("Unarchive", systemImage: "tray.and.arrow.up")
                                    }
                                }
                        }
                    }
                }
            }
        }
        .navigationDestination(for: BillGroup.self) { group in
            if let userID = vm.currentUser?.id {
                GroupDetailView(
                    group: group,
                    currentUserID: userID,
                    onGroupStatusChanged: {
                        await vm.refresh()
                        await vm.loadArchivedGroups()
                    },
                    onExpensesChanged: { await vm.loadAll(force: true) }
                )
            }
        }
    }

    private var groupsHeader: some View {
        XBillPageHeader(title: "Groups") {
            XBillCircularIconButton(
                systemImage: "plus",
                accessibilityLabel: "Create Group"
            ) {
                showCreateGroup = true
            }
            .accessibilityIdentifier("xBill.groups.createButton")
        }
        .padding(.horizontal, -AppSpacing.lg)
    }

    private func groupRow(_ group: BillGroup, isArchived: Bool) -> some View {
        let memberCount = vm.groupMemberCounts[group.id] ?? 0
        let net = vm.groupNetBalances[group.id] ?? .zero
        let subtitle = memberCount > 0
            ? "\(memberCount) member\(memberCount == 1 ? "" : "s") · \(group.currency)"
            : group.currency

        return XBillGroupCard(
            group: group,
            subtitle: subtitle,
            trailing: isArchived ? "Archived" : nil,
            balanceLabel: !isArchived && net != .zero ? (net > 0 ? "Owed to you" : "You owe") : nil,
            balanceAmount: !isArchived && net != .zero ? abs(net) : nil,
            balanceDirection: net > 0 ? .positive : .negative,
            showsStatusChip: isArchived,
            showsChevron: true
        )
        .opacity(isArchived ? 0.72 : 1)
    }

    private func groupCountText(_ count: Int) -> String {
        "\(count) group\(count == 1 ? "" : "s")"
    }
}

#Preview("Groups") {
    GroupListView(vm: HomeViewModel())
}

#Preview("Groups Dark") {
    GroupListView(vm: HomeViewModel())
        .preferredColorScheme(.dark)
}
