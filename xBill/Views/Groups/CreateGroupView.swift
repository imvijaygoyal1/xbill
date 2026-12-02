//
//  CreateGroupView.swift
//  xBill
//
//  Copyright © 2026 Vijay Goyal. All rights reserved.
//

import SwiftUI

struct CreateGroupView: View {
    let onCreated: (BillGroup) async -> Void
    var inviterName: String = "Someone"
    var onCancel: (() -> Void)?

    @State private var name: String = ""
    @State private var selectedEmoji: String = "💸"
    @State private var currency: String = "USD"
    @State private var inviteEmail: String = ""
    @State private var isLoading: Bool = false
    @State private var error: AppError?
    /// INV-10: set when the group was created but its invite email failed. Shown before the sheet
    /// closes, because a message raised after dismissal has nowhere to appear.
    @State private var unsentInvite: (group: BillGroup, email: String)?

    @Environment(\.dismiss) private var dismiss

    private let emojis = [
        "💸", "💰", "🍕", "🍺", "🏠", "✈️", "🎮", "🎬", "🛒", "🏋️",
        "🎵", "🚗", "💊", "📚", "🌮", "🍣", "⚽", "🎯", "🎁", "🧳"
    ]

    private let currencies = ExchangeRateService.commonCurrencies

    var canCreate: Bool {
        let trimmedName = name.trimmingCharacters(in: .whitespaces)
        guard !trimmedName.isEmpty else { return false }
        let trimmedEmail = inviteEmail.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedEmail.isEmpty { return isValidEmail(trimmedEmail) }
        return true
    }

    private func isValidEmail(_ email: String) -> Bool {
        let pattern = #"^[^\s@]+@[^\s@]+\.[^\s@]{2,}$"#
        return email.range(of: pattern, options: .regularExpression) != nil
    }

    var body: some View {
        NavigationStack {
            XBillScreenContainer(
                horizontalPadding: AppSpacing.lg,
                bottomPadding: AppSpacing.floatingActionBottomPadding
            ) {
                        XBillPageHeader(
                            title: "New Group",
                            subtitle: "Name your group, pick a visual, and choose a default currency.",
                            showsBackButton: true,
                            backAction: {
                                if let onCancel {
                                    onCancel()
                                } else {
                                    dismiss()
                                }
                            }
                        )
                        .padding(.horizontal, -AppSpacing.lg)

                        formSection("Group Name") {
                            XBillTextField(placeholder: "e.g. Weekend Trip", text: $name)
                                .autocorrectionDisabled()
                        }

                        formSection("Icon") {
                            XBillIconPickerGrid(icons: emojis, selectedIcon: $selectedEmoji)
                        }

                        formSection("Currency") {
                            Picker("Currency", selection: $currency) {
                                ForEach(currencies, id: \.self) { code in
                                    Text(code).tag(code)
                                }
                            }
                            .pickerStyle(.menu)
                            .tint(AppColors.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .frame(minHeight: AppSpacing.tapTarget)
                        }

                        formSection("Invite by Email") {
                            XBillTextField(placeholder: "friend@email.com", text: $inviteEmail, keyboardType: .emailAddress)
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                            Text("You can also invite people after the group is created.")
                                .font(.appCaption)
                                .foregroundStyle(AppColors.textSecondary)
                        }
            } stickyBottom: {
                XBillPrimaryButton(
                    title: "Create Group",
                    icon: "checkmark",
                    isLoading: isLoading,
                    isDisabled: !canCreate
                ) {
                    Task { await create() }
                }
                .accessibilityIdentifier("xBill.createGroup.submitButton")
                .padding(AppSpacing.md)
                .background(.ultraThinMaterial)
            }
            .navigationBarBackButtonHidden()
            .toolbar(.hidden, for: .navigationBar)
        }
        .errorAlert(error: $error)
        .alert("Invite not sent",
               isPresented: Binding(get: { unsentInvite != nil }, set: { if !$0 { finishAfterUnsentInvite() } })) {
            Button("OK") { finishAfterUnsentInvite() }
        } message: {
            Text("\(unsentInvite?.group.name ?? "The group") was created, but the invite to \(unsentInvite?.email ?? "that address") wasn't sent. You can invite them from the group's Invite screen.")
        }
    }

    private func formSection<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: AppSpacing.sm) {
            Text(title.uppercased())
                .font(.appCaptionMedium)
                .tracking(1.08)
                .foregroundStyle(AppColors.textSecondary)
            content()
        }
        .xbillCard()
    }

    // MARK: - Action

    private func create() async {
        guard let userID = AuthService.shared.currentUserID else {
            error = .unauthenticated
            return
        }
        isLoading = true
        defer { isLoading = false }
        do {
            let group = try await GroupService.shared.createGroup(
                name: name.trimmingCharacters(in: .whitespaces),
                emoji: selectedEmoji,
                currency: currency,
                createdBy: userID
            )
            let trimmedEmail = inviteEmail.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedEmail.isEmpty {
                do {
                    try await GroupService.shared.inviteMembers(
                        emails: [trimmedEmail],
                        groupID: group.id,
                        groupName: group.name,
                        groupEmoji: group.emoji,
                        inviterName: inviterName,
                        createdBy: userID
                    )
                } catch {
                    // INV-10: this was `try?`, so a failed invite was indistinguishable from a sent
                    // one. The group exists either way; say plainly that the email did not go.
                    AppDiagnostics.log(.sync, "CreateGroupView.invite.failed", [
                        ("error", AppDiagnostics.describe(error))
                    ])
                    unsentInvite = (group, trimmedEmail)
                    return
                }
            }
            await onCreated(group)
            dismiss()
        } catch {
            guard !AppError.isSilent(error) else { return }
            self.error = AppError.from(error)
        }
    }
}

extension CreateGroupView {
    fileprivate func finishAfterUnsentInvite() {
        guard let pending = unsentInvite else { return }
        unsentInvite = nil
        Task {
            await onCreated(pending.group)
            dismiss()
        }
    }
}

#Preview {
    CreateGroupView { _ in }
}
