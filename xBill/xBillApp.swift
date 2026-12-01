//
//  xBillApp.swift
//  xBill
//
//  Copyright © 2026 Vijay Goyal. All rights reserved.
//

import SwiftUI
import UIKit
import CoreSpotlight
import UserNotifications
import OSLog

// MARK: - AppDelegate (handles APNs device token + quick actions + notification routing)

class AppDelegate: NSObject, UIApplicationDelegate, @preconcurrency UNUserNotificationCenterDelegate {

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--reset-state") {
            if let bundleID = Bundle.main.bundleIdentifier {
                UserDefaults.standard.removePersistentDomain(forName: bundleID)
            }
            KeychainManager.shared.deleteAllForUITesting()
        }
        #endif

        UNUserNotificationCenter.current().delegate = self
        // PUSH-01: no push-preference defaults are registered here any more. These four keys
        // registered `false`, which is how a user who had never opened Profile silently suppressed
        // notifications for everyone in their groups. Preferences are server-side now and default
        // to on; `NotificationPreferencesService.cached` supplies the offline view.
        registerShortcutItems()
        // One-time cleanup: remove expense Spotlight entries — expense titles contain
        // financial data visible from the lock screen, bypassing App Lock.
        if !UserDefaults.standard.bool(forKey: "spotlightExpensesCleared_v1") {
            SpotlightService.removeAllExpenses()
            UserDefaults.standard.set(true, forKey: "spotlightExpensesCleared_v1")
        }

        // Handle cold-launch from a shortcut (return false so performActionFor is NOT called again)
        if let shortcutItem = launchOptions?[.shortcutItem] as? UIApplicationShortcutItem {
            if let action = quickAction(for: shortcutItem.type) {
                AppState.shared.pendingQuickAction = action
            }
            return false
        }
        return true
    }

    func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        let tokenString = deviceToken.map { String(format: "%02x", $0) }.joined()
        // L-05: Log registration failures instead of silently swallowing them.
        // The previous try? discarded errors making token-registration failures invisible.
        Task {
            do {
                guard await NotificationService.shared.isPushAuthorized() else {
                    try await AuthService.shared.deleteDeviceTokens()
                    return
                }
                try await AuthService.shared.updateDeviceToken(tokenString)
            } catch {
                Logger(subsystem: "com.vijaygoyal.xbill", category: "Push")
                    .error("Token registration failed: \(error)")
            }
        }
    }

    func application(
        _ application: UIApplication,
        didFailToRegisterForRemoteNotificationsWithError error: Error
    ) {
        // Non-critical — push notifications degrade gracefully
    }

    // MARK: - UNUserNotificationCenterDelegate

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound, .badge])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let userInfo = response.notification.request.content.userInfo
        Task { @MainActor in
            if let groupIDString = userInfo["groupId"] as? String,
               let groupID = UUID(uuidString: groupIDString) {
                AppState.shared.pendingNotificationTarget = .group(groupID)
            } else {
                // Notifications without a group target still have a useful
                // destination in the Activity tab.
                AppState.shared.pendingNotificationTarget = .activity
            }
        }
        completionHandler()
    }

    func application(
        _ application: UIApplication,
        performActionFor shortcutItem: UIApplicationShortcutItem,
        completionHandler: @escaping (Bool) -> Void
    ) {
        if let action = quickAction(for: shortcutItem.type) {
            AppState.shared.pendingQuickAction = action
            completionHandler(true)
        } else {
            completionHandler(false)
        }
    }

    // MARK: - Helpers

    private func registerShortcutItems() {
        UIApplication.shared.shortcutItems = [
            UIApplicationShortcutItem(
                type: "com.vijaygoyal.xbill.addExpense",
                localizedTitle: "Add Expense",
                localizedSubtitle: nil,
                icon: UIApplicationShortcutIcon(systemImageName: "plus.circle")
            ),
            UIApplicationShortcutItem(
                type: "com.vijaygoyal.xbill.scanReceipt",
                localizedTitle: "Scan Receipt",
                localizedSubtitle: nil,
                icon: UIApplicationShortcutIcon(systemImageName: "doc.text.viewfinder")
            )
        ]
    }

    private func quickAction(for type: String) -> AppState.QuickAction? {
        switch type {
        case "com.vijaygoyal.xbill.addExpense":  return .addExpense
        case "com.vijaygoyal.xbill.scanReceipt": return .scanReceipt
        default: return nil
        }
    }
}

// MARK: - App

@main
struct xBillApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @State private var authVM = AuthViewModel()

    init() {
        // Must be installed before any UI exists: a UIKit assertion aborts through
        // `objc_exception_throw`, and the exception's `reason` — absent from the `.ips`
        // report — is the only place the fault is actually described.
        AppDiagnostics.installUncaughtExceptionLogger()
        AppDiagnostics.startMainThreadWatchdog()
        // HANG-01: Apple's hang reports, kept on the phone until the person shares them. Works in
        // Release, which the DEBUG watchdog above does not.
        HangReportStore.shared.start()
        #if DEBUG
        switch ProcessInfo.processInfo.environment["XBILL_UITEST_SEED_HANG"] {
        case "1": HangReportStore.shared.seedSampleReportForUITesting()
        case "0": HangReportStore.shared.removeAllForUITesting()
        default: break
        }
        #endif
    }

    var body: some Scene {
        WindowGroup {
            ContentView(authVM: authVM)
                .environment(AppState.shared)
                // loadCurrentUser() is called by startListeningToAuthChanges() when the
                // .initialSession event fires. A second concurrent call here races with
                // that one — if it throws first, it clears currentUser while the listener
                // is still setting it, causing the landing-page ↔ welcome-screen loop.
                .task { await authVM.startListeningToAuthChanges() }
                .onOpenURL { url in handle(deepLink: url) }
                // Universal links arrive as a browsing-web activity, NOT through onOpenURL. Both
                // routes go through the same parser so they cannot drift apart.
                .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
                    guard let url = activity.webpageURL else { return }
                    handle(deepLink: url)
                }
                .onContinueUserActivity(CSSearchableItemActionType) { activity in
                    guard let identifier = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String else { return }
                    let parts = identifier.split(separator: ":", maxSplits: 1)
                    guard parts.count == 2, let uuidString = parts.last, let uuid = UUID(uuidString: String(uuidString)) else { return }
                    if parts.first == "group" {
                        AppState.shared.spotlightTarget = .group(uuid)
                    }
                }
                .tint(Color.brandPrimary)
        }
    }

    /// Single entry point for every inbound URL, whatever delivered it.
    private func handle(deepLink url: URL) {
        switch DeepLinkParser.parse(url) {
        case .joinGroup(let token):
            authVM.pendingJoinRequest = InviteJoinRequest(token: token)
        case .addFriend(let userID):
            AppState.shared.pendingAddFriendUserID = userID
        case .authCallback:
            Task { try? await SupabaseManager.shared.auth.session(from: url) }
        case .none:
            break
        }
    }
}
