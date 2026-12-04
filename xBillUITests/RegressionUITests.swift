//
//  RegressionUITests.swift
//  xBill
//
//  Copyright © 2026 Vijay Goyal. All rights reserved.
//

import XCTest

// MARK: - RegressionUITests

@MainActor
final class RegressionUITests: XCTestCase {

    private var app: XCUIApplication!
    private struct RegressionFailure: Error {}

    /// Set once per process, so the first-run cost is paid outside any single test's assertions.
    private static var didAbsorbFirstRun = false

    override func setUp() async throws {
        try await super.setUp()
        continueAfterFailure = false
        executionTimeAllowance = 180
        app = XCUIApplication()
        absorbFirstRunIfNeeded()
        launch(route: "groups")
    }

    /// Get the simulator to a signed-in, onboarded, prompt-dismissed state **before** the first
    /// test asserts anything.
    ///
    /// `RELEASE_VERIFICATION.md` requires erasing the simulator before a release UI run, and
    /// whichever test runs first then absorbs the entire cold-start cost: first launch, first
    /// sign-in over the network, the onboarding pages (`hasCompletedOnboarding` is reset by the
    /// erase) and the notification permission sheet (`hasPromptedNotification` likewise). Every
    /// later test runs warm.
    ///
    /// Tests are ordered alphabetically, so that cost always landed on
    /// `testAddFriendStopsScrollingAtItsContentHeight` — which failed on 2026-08-25 and 08-26 in
    /// **three different places across three runs**: `tapTab` finding no Friends tab, the Friends
    /// header never arriving, and the email auth form never appearing. Three symptoms, one cause:
    /// waits tuned for a warm simulator, applied to a cold one.
    ///
    /// Four hypotheses were proposed and disproved before this — a permission sheet covering the
    /// tab bar, the DEBUG route harness having no tab bar, the Friends header sitting behind a
    /// loading branch, and plain slowness. Each was plausible; none survived a differential test.
    /// What identified it was the ordering: **21 of 22 tests pass, and the failure is always the
    /// alphabetically first one.**
    ///
    /// Deliberately tolerant: a failure here must not fail a test, because this is not the thing
    /// under test. If it does not succeed, the test proceeds and fails on its own terms.
    private func absorbFirstRunIfNeeded() {
        guard !Self.didAbsorbFirstRun else { return }
        Self.didAbsorbFirstRun = true

        launchMainApp(initialTab: "groups")
        try? signInIfNeeded()
        dismissNotificationPromptIfNeeded(timeout: 8)
        _ = groupSurfaceExists(timeout: 30)
        app.terminate()
    }

    override func tearDown() async throws {
        app = nil
        try await super.tearDown()
    }

    func testCoreGroupExpenseArchiveRegression() throws {
        try signInIfNeeded()

        let groupName = uniqueName(prefix: "Regression")
        let expenseTitle = "Regression dinner \(uniqueSuffix())"

        try createGroup(named: groupName)
        try openGroup(named: groupName)
        try addExpense(title: expenseTitle, amount: "42.50")

        let expenseRow = expenseRowButton(title: expenseTitle)
        XCTAssertTrue(expenseRow.waitForExistence(timeout: 8), "Saved expense should appear in the group expense list.")

        try openGroupTab("Balances")
        XCTAssertTrue(app.buttons["Expenses"].waitForExistence(timeout: 3), "Balances tab should load without leaving group detail.")

        try openGroupTab("Settle Up")
        XCTAssertTrue(app.buttons["Expenses"].waitForExistence(timeout: 3), "Settle Up tab should load without leaving group detail.")

        try openGroupTab("Expenses")
        try archiveCurrentGroup()
        XCTAssertTrue(groupSurfaceExists(timeout: 8), "Archiving should return to the Groups screen.")
        XCTAssertFalse(
            activeGroupButton(named: groupName).waitForExistence(timeout: 2),
            "Archived regression group should not remain in the active group list."
        )
    }

    /// CONC-01. The optimistic-concurrency guard (migration 051) is unreachable from the unit
    /// suite: it lives in `saveEdit()`, which builds a 9-key RPC payload and talks to PostgREST.
    ///
    /// This is the check that would have caught the ordering hazard the plan warns about — a
    /// client sending `p_expected_updated_at` to a database that has not been migrated resolves
    /// to no function at all and fails with `PGRST202`, killing expense editing outright. A green
    /// unit suite says nothing about it, because PostgREST resolves an RPC by the exact key set
    /// it receives and no test in this project sends one.
    ///
    /// Uses its own disposable `Regression-` group, never a real user's expense.
    func testExpenseEditSendsConcurrencyTokenRegression() throws {
        try signInIfNeeded()

        let groupName = uniqueName(prefix: "Regression")
        let expenseTitle = "Concurrency \(uniqueSuffix())"

        try createGroup(named: groupName)
        try openGroup(named: groupName)
        try addExpense(title: expenseTitle, amount: "42.50")

        let expenseRow = expenseRowButton(title: expenseTitle)
        XCTAssertTrue(expenseRow.waitForExistence(timeout: 8), "Saved expense should appear before editing.")
        expenseRow.tap()
        XCTAssertTrue(app.otherElements["xBill.expenseDetail.screen"].waitForExistence(timeout: 8)
                      || app.staticTexts[expenseTitle].waitForExistence(timeout: 4),
                      "Expense detail should open.")

        let actions = app.buttons["xBill.expenseDetail.actions"]
        XCTAssertTrue(actions.waitForExistence(timeout: 8), "Expense overflow menu should be available.")
        XCTAssertTrue(tapElement(actions), "Expense overflow menu should be tappable.")

        let editButton = app.buttons["xBill.expenseDetail.editButton"]
        XCTAssertTrue(editButton.waitForExistence(timeout: 4), "Edit Expense action should be available.")
        editButton.tap()

        let amountField = app.textFields["xBill.editExpense.amountField"]
        XCTAssertTrue(amountField.waitForExistence(timeout: 6), "Edit sheet amount field should be visible.")
        clearAndType("55.25", into: amountField)
        // The field is trailing-aligned: a centre tap puts the caret BEFORE the old value, so the
        // deletes remove nothing and the field reads "55.2542.5" (2026-11-28). Assert what was
        // actually typed rather than trusting the helper.
        XCTAssertEqual(amountField.value as? String, "55.25", "Amount field should hold exactly the new value.")
        dismissKeyboardIfNeeded()

        let save = app.buttons["xBill.editExpense.saveButton"]
        XCTAssertTrue(save.waitForExistence(timeout: 4), "Edit sheet should expose Save.")
        // EDIT-01: on iOS 27 Save rendered permanently disabled and the tap was a silent no-op,
        // which surfaced only as "the sheet did not dismiss". Fail here, with the real cause.
        XCTAssertTrue(save.isEnabled, "Save must be enabled once the sheet shows a title.")
        save.tap()

        // The whole point: the save must COMPLETE. Against an unmigrated database this fails with
        // PGRST202 and the sheet stays up with an alert, so a dismissed sheet is the signal.
        XCTAssertFalse(app.staticTexts["Edit Expense"].waitForExistence(timeout: 8),
                       "Edit sheet should dismiss on a successful save — it stays up if the RPC fails (e.g. PGRST202 against an unmigrated database).")

        let failureAlert = app.alerts.firstMatch
        if failureAlert.waitForExistence(timeout: 2) {
            XCTFail("Saving the edit raised an alert: \(failureAlert.label)")
        }

        XCTAssertTrue(waitForLabel(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "55.25")).firstMatch,
                                   toContain: "55.25", timeout: 8),
                      "Edited amount should be reflected after the save round-trips.")

        // EDIT-02: a SECOND edit from the same screen. The first save moves the row's
        // `updated_at`; if the screen keeps the token it loaded, this save conflicts with the
        // user's own first edit ("<you> changed this expense while you were editing"). Reported
        // from the owner's phone on 2026-11-28.
        XCTAssertTrue(actions.waitForExistence(timeout: 8), "Expense overflow menu should still be available.")
        XCTAssertTrue(tapElement(actions), "Expense overflow menu should be tappable a second time.")
        XCTAssertTrue(editButton.waitForExistence(timeout: 4), "Edit Expense should be available a second time.")
        editButton.tap()

        XCTAssertTrue(amountField.waitForExistence(timeout: 6), "Edit sheet should reopen.")
        clearAndType("60.75", into: amountField)
        XCTAssertEqual(amountField.value as? String, "60.75", "Amount field should hold exactly the second value.")
        dismissKeyboardIfNeeded()
        XCTAssertTrue(save.waitForExistence(timeout: 4) && save.isEnabled, "Save must be enabled on the second edit.")
        save.tap()

        if app.alerts.firstMatch.waitForExistence(timeout: 6) {
            XCTFail("Second edit raised an alert (self-conflict?): \(app.alerts.firstMatch.label) — \(app.alerts.firstMatch.staticTexts.allElementsBoundByIndex.map(\.label))")
        }
        XCTAssertFalse(app.staticTexts["Edit Expense"].waitForExistence(timeout: 4),
                       "Edit sheet should dismiss after the second save.")
    }

    /// EDIT-02: two edits in a row from Home → Recent Expenses. Home builds `ExpenseDetailView`
    /// with no `onUpdated`, so after the first save the screen may keep the `updated_at` it
    /// loaded. The second save would then conflict with the user's own first edit. Reported from
    /// the owner's phone on 2026-11-28.
    func testExpenseEditTwiceFromHomeRegression() throws {
        try signInIfNeeded()

        let groupName = uniqueName(prefix: "Regression")
        let expenseTitle = "HomeEdit \(uniqueSuffix())"
        try createGroup(named: groupName)
        try openGroup(named: groupName)
        try addExpense(title: expenseTitle, amount: "10.00")
        XCTAssertTrue(expenseRowButton(title: expenseTitle).waitForExistence(timeout: 8), "Expense should be saved.")

        // Relaunch on Home so Recent Expenses is loaded fresh and includes the new expense.
        launchMainApp(initialTab: "home")
        try signInIfNeeded()
        // A relaunch can raise the notification prompt over Home (2026-11-28 full run).
        dismissNotificationPromptIfNeeded(timeout: 5)
        // Recent Expenses sits below the group list, off-screen on a populated account.
        let homeRow = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", expenseTitle)).firstMatch
        _ = homeRow.waitForExistence(timeout: 8)
        for _ in 0..<8 where !(homeRow.exists && homeRow.isHittable) {
            app.swipeUp()
        }
        XCTAssertTrue(homeRow.exists && homeRow.isHittable, "Expense should appear in Home → Recent Expenses.")
        homeRow.tap()

        try editOpenExpenseAmount(to: "15.00", attempt: "first")
        try editOpenExpenseAmount(to: "20.00", attempt: "second")

        // EDIT-03 (owner's iPhone, 2026-11-29): go BACK to Home and reopen the same expense.
        // Home's realtime stream does not watch `expenses`, and Home passes no `onUpdated`, so
        // its row still holds the pre-edit token. Reopening it must not conflict with the
        // user's own earlier save.
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(homeRow.waitForExistence(timeout: 6), "Home row should be visible after going back.")
        for _ in 0..<8 where !homeRow.isHittable { app.swipeUp() }
        homeRow.tap()
        try editOpenExpenseAmount(to: "25.00", attempt: "reopened-from-Home")
    }

    /// EDIT-04 (owner's iPhone, 2026-11-29): "immediately after editing an expense, when I tap on
    /// that same expense, it becomes unresponsive." Group path: edit, save, go back, and tap the
    /// same row at once — the detail must open and its menu must respond.
    func testReopenSameExpenseImmediatelyAfterEditRegression() throws {
        try signInIfNeeded()

        let groupName = uniqueName(prefix: "Regression")
        let expenseTitle = "Reopen \(uniqueSuffix())"
        try createGroup(named: groupName)
        try openGroup(named: groupName)
        try addExpense(title: expenseTitle, amount: "10.00")
        let row = expenseRowButton(title: expenseTitle)
        XCTAssertTrue(row.waitForExistence(timeout: 8), "Expense should be saved.")
        XCTAssertTrue(tapElement(row), "Expense row should open.")

        try editOpenExpenseAmount(to: "12.00", attempt: "first")

        app.navigationBars.buttons.element(boundBy: 0).tap()
        // No settling wait: the owner tapped straight away.
        XCTAssertTrue(row.waitForExistence(timeout: 4), "Row should be back on the group screen.")
        row.tap()

        let actions = app.buttons["xBill.expenseDetail.actions"]
        XCTAssertTrue(actions.waitForExistence(timeout: 6), "Reopened expense detail should appear.")
        XCTAssertTrue(tapElement(actions), "Reopened expense's menu should respond.")
        XCTAssertTrue(app.buttons["xBill.expenseDetail.editButton"].waitForExistence(timeout: 4),
                      "Reopened expense's menu should open.")
        // A second edit from the reopened screen must also save.
        app.buttons["xBill.expenseDetail.editButton"].tap()
        let amountField = app.textFields["xBill.editExpense.amountField"]
        XCTAssertTrue(amountField.waitForExistence(timeout: 6), "Edit sheet should open on the reopened screen.")
        app.buttons["Cancel"].firstMatch.tap()
    }

    /// LIVE-01: Home must hear about a change somebody else made, without being touched.
    ///
    /// OFFLINE-01 end to end. The 1.10 build passed every unit test and still refused this on the
    /// owner's phone (2026-12-03): `GroupDetailView.openAddExpense()` blocked the sheet with
    /// "You're Offline" before the view model's queue branch could run. Only a test that goes
    /// through the real button can see a gate like that.
    func testOfflineAddQueuesThenSendsRegression() throws {
        try signInIfNeeded()
        let groupName = uniqueName(prefix: "Regression")
        let title = "Offline \(uniqueSuffix())"
        try createGroup(named: groupName)
        // Offline only cached groups exist, as for a real user. Creating a group does not write
        // the cached list (only a full load does), so relaunch online once and open it, caching
        // the list, the group and its members, the way anyone has seen a group before losing signal.
        launchMainApp(initialTab: "groups")
        try signInIfNeeded()
        dismissNotificationPromptIfNeeded()
        tapGroupsTabIfPossible()
        try openGroup(named: groupName)

        launchMainApp(initialTab: "groups", forceOffline: true)
        try signInIfNeeded()
        dismissNotificationPromptIfNeeded()
        tapGroupsTabIfPossible()
        try openGroup(named: groupName)

        let add = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Add Expense")).firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 4), "The Add Expense button should be shown offline.")
        add.tap()
        XCTAssertTrue(app.staticTexts["xBill.pageHeader.title.Add Expense"].waitForExistence(timeout: 6),
                      "Add Expense must open offline (OFFLINE-01), not stop at a 'You're Offline' alert.")
        let titleField = app.textFields["xBill.addExpense.titleField"]
        XCTAssertTrue(titleField.waitForExistence(timeout: 4), "Expense title field should be visible.")
        typeInto(titleField, title)
        let amountField = app.textFields["xBill.addExpense.amountField"]
        XCTAssertTrue(amountField.waitForExistence(timeout: 4), "Amount field should be visible.")
        typeInto(amountField, "12.00")
        dismissKeyboardIfNeeded()
        let save = app.buttons["xBill.addExpense.saveButton"]
        XCTAssertTrue(save.waitForExistence(timeout: 4) && save.isEnabled, "Save should be enabled.")
        save.tap()
        XCTAssertTrue(app.staticTexts["xBill.pageHeader.title.Add Expense"].waitForNonExistence(timeout: 8),
                      "Saving offline should close the sheet.")
        let pending = app.descendants(matching: .any)["xBill.pendingExpenseRow.\(title)"].firstMatch
        XCTAssertTrue(pending.waitForExistence(timeout: 8), "The expense should show as Waiting to send.")

        // Back online: the launch flush sends it.
        launchMainApp(initialTab: "groups")
        try signInIfNeeded()
        dismissNotificationPromptIfNeeded()
        tapGroupsTabIfPossible()
        try openGroup(named: groupName)
        XCTAssertTrue(expenseRowButton(title: title).waitForExistence(timeout: 15),
                      "The queued expense should be sent and appear once back online.")
        XCTAssertFalse(app.descendants(matching: .any)["xBill.pendingExpenseRow.\(title)"].exists,
                       "Nothing should still be waiting after the send.")
    }

    /// The write comes from `RemoteBackend`, outside the app, standing in for another member's
    /// phone. A write made through the app proves nothing here: since EDIT-04 the app refreshes
    /// Home after its own writes, so only realtime can deliver this one. Rename, then delete.
    func testHomeShowsAnExpenseChangedOutsideTheAppRegression() throws {
        try signInIfNeeded()

        let groupName = uniqueName(prefix: "Regression")
        let title = "Live \(uniqueSuffix())"
        try createGroup(named: groupName)
        try openGroup(named: groupName)
        try addExpense(title: title, amount: "10.00")
        XCTAssertTrue(expenseRowButton(title: title).waitForExistence(timeout: 8), "Expense should be saved.")

        launchMainApp(initialTab: "home")
        try signInIfNeeded()
        dismissNotificationPromptIfNeeded(timeout: 5)
        let homeRow = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
        _ = homeRow.waitForExistence(timeout: 8)
        for _ in 0..<8 where !(homeRow.exists && homeRow.isHittable) { app.swipeUp() }
        XCTAssertTrue(homeRow.exists, "Expense should appear in Home → Recent Expenses.")

        let email = try XCTUnwrap(testCredential(named: "XBILL_TEST_EMAIL"))
        let password = try XCTUnwrap(testCredential(named: "XBILL_TEST_PASSWORD"))
        let remote = try RemoteBackend.signIn(email: email, password: password) { self.testCredential(named: $0) }
        let id = try remote.expenseID(titled: title)

        // Give the channel a moment to finish subscribing after the relaunch; an event sent before
        // the subscription exists is never delivered, and that would not be the defect under test.
        sleep(3)
        let renamed = "\(title) remote"
        try remote.renameExpense(id: id, to: renamed)
        let renamedRow = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", renamed)).firstMatch
        XCTAssertTrue(renamedRow.waitForExistence(timeout: 15),
                      "Home should show a rename made outside the app, with no user action.")

        try remote.deleteExpense(id: id)
        let gone = NSPredicate(format: "exists == false")
        let deleted = XCTNSPredicateExpectation(predicate: gone, object: renamedRow)
        XCTAssertEqual(XCTWaiter().wait(for: [deleted], timeout: 15), .completed,
                       "Home should drop an expense deleted outside the app, with no user action.")
    }

    /// LIVE-03: the group screen hears an expense another member renamed or deleted. Before, it
    /// refreshed only when opened or pulled. The write comes from `RemoteBackend`, outside the app,
    /// because the app refreshes after its own writes and would pass either way.
    func testGroupScreenShowsAnExpenseChangedOutsideTheAppRegression() throws {
        try signInIfNeeded()

        let groupName = uniqueName(prefix: "Regression")
        let title = "GLive \(uniqueSuffix())"
        try createGroup(named: groupName)
        try openGroup(named: groupName)
        try addExpense(title: title, amount: "10.00")
        XCTAssertTrue(expenseRowButton(title: title).waitForExistence(timeout: 8), "Expense should be saved.")

        let email = try XCTUnwrap(testCredential(named: "XBILL_TEST_EMAIL"))
        let password = try XCTUnwrap(testCredential(named: "XBILL_TEST_PASSWORD"))
        let remote = try RemoteBackend.signIn(email: email, password: password) { self.testCredential(named: $0) }
        let id = try remote.expenseID(titled: title)

        sleep(3) // let the screen's channel finish subscribing; an earlier event is never delivered
        let renamed = "\(title) remote"
        try remote.renameExpense(id: id, to: renamed)
        XCTAssertTrue(expenseRowButton(title: renamed).waitForExistence(timeout: 15),
                      "The group screen should show a rename made outside the app, with no user action.")

        try remote.deleteExpense(id: id)
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"),
                                             object: expenseRowButton(title: renamed))
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 15), .completed,
                       "The group screen should drop an expense deleted outside the app.")
    }

    /// HANG-01: with a freeze report on the phone, Profile offers it through the share sheet.
    /// A real hang cannot be produced on demand, so a DEBUG launch flag seeds one sample report.
    func testShareDiagnosticsAppearsWithAHangReportRegression() throws {
        try signInIfNeeded()
        let share = app.buttons["xBill.profile.shareDiagnostics"]

        // No reports: the row must not exist (an inert control invites taps that do nothing).
        openProfile(seedingHang: "0")
        for _ in 0..<6 { app.swipeUp() }
        XCTAssertTrue(app.buttons["xBill.profile.signOutButton"].waitForExistence(timeout: 4),
                      "Should have scrolled to the bottom of Profile.")
        XCTAssertFalse(share.exists, "Share diagnostics must be hidden when there are no reports.")

        // One report: the row appears and opens the share sheet.
        openProfile(seedingHang: "1")
        for _ in 0..<6 where !(share.exists && share.isHittable) { app.swipeUp() }
        XCTAssertTrue(share.waitForExistence(timeout: 4), "Share diagnostics should appear when a report exists.")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "profile-share-diagnostics"
        shot.lifetime = .keepAlways
        add(shot)
        XCTAssertTrue(tapElement(share), "Share diagnostics should be tappable.")

        let sheet = app.otherElements["ActivityListView"]
        let copy = app.buttons["Copy"]
        let saveToFiles = app.cells["Save to Files"]
        let appeared = sheet.waitForExistence(timeout: 8) || copy.exists || saveToFiles.exists
        XCTAssertTrue(appeared, "Tapping Share diagnostics should open the share sheet.")
        let close = app.buttons["Close"]
        if close.exists { close.tap() } else { app.swipeDown() }
    }

    private func openProfile(seedingHang value: String) {
        app.terminate()
        app.launchArguments = []
        app.launchEnvironment = ["XBILL_INITIAL_TAB": "profile", "XBILL_UITEST_SEED_HANG": value]
        app.launch()
        dismissNotificationPromptIfNeeded(timeout: 5)
        if !app.staticTexts["xBill.pageHeader.title.Profile"].waitForExistence(timeout: 6) {
            tapTab(identifier: "xBill.tab.profile", label: "Profile")
        }
        XCTAssertTrue(app.staticTexts["xBill.pageHeader.title.Profile"].waitForExistence(timeout: 8), "Profile tab should load.")
    }

    /// Edits the amount of the expense whose detail screen is open, and asserts the save completed
    /// with no alert.
    private func editOpenExpenseAmount(to amount: String, attempt: String) throws {
        let actions = app.buttons["xBill.expenseDetail.actions"]
        XCTAssertTrue(actions.waitForExistence(timeout: 8), "Expense overflow menu should be available (\(attempt) edit).")
        XCTAssertTrue(tapElement(actions), "Expense overflow menu should be tappable (\(attempt) edit).")
        let editButton = app.buttons["xBill.expenseDetail.editButton"]
        XCTAssertTrue(editButton.waitForExistence(timeout: 4), "Edit Expense should be available (\(attempt) edit).")
        editButton.tap()

        let amountField = app.textFields["xBill.editExpense.amountField"]
        XCTAssertTrue(amountField.waitForExistence(timeout: 6), "Edit sheet should open (\(attempt) edit).")
        clearAndType(amount, into: amountField)
        XCTAssertEqual(amountField.value as? String, amount, "Amount field should hold exactly \(amount).")
        dismissKeyboardIfNeeded()

        let save = app.buttons["xBill.editExpense.saveButton"]
        XCTAssertTrue(save.waitForExistence(timeout: 4) && save.isEnabled, "Save must be enabled (\(attempt) edit).")
        save.tap()

        if app.alerts.firstMatch.waitForExistence(timeout: 6) {
            let texts = app.alerts.firstMatch.staticTexts.allElementsBoundByIndex.map(\.label)
            XCTFail("The \(attempt) edit raised an alert: \(texts)")
        }
        XCTAssertFalse(app.staticTexts["Edit Expense"].waitForExistence(timeout: 4),
                       "Edit sheet should dismiss after the \(attempt) save.")
    }

    func testPaymentReturnSurvivesAppReactivationRegression() throws {
        try signInIfNeeded()

        let groupName = uniqueName(prefix: "PaymentReturn")
        try createGroup(named: groupName)
        try openGroup(named: groupName)
        try addExpense(title: "Reactivation expense \(uniqueSuffix())", amount: "24.00")
        try openGroupTab("Settle Up")

        // Venmo uses a custom URL scheme and PayPal may return through Safari, but both
        // produce the same foreground transition in xBill.
        XCUIDevice.shared.press(.home)
        app.activate()

        XCTAssertTrue(
            app.staticTexts["All Settled Up!"].waitForExistence(timeout: 10)
                || app.staticTexts["Couldn’t Refresh Balances"].waitForExistence(timeout: 1)
                || app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "xBill.settleUp.recordPaymentButton.")).firstMatch.waitForExistence(timeout: 1),
            "Settle Up should resolve after app reactivation instead of remaining on Refreshing balances."
        )
        XCTAssertFalse(
            app.staticTexts["Refreshing balances…"].waitForExistence(timeout: 1),
            "The balance spinner should not remain visible after app reactivation."
        )

        // Returning from a payment handoff must never raise a generic error alert.
        // GroupDetailView loads with showError: false on both .task and the
        // scenePhase transition, but HomeViewModel.loadAll() also runs on
        // didBecomeActive and its alert is bound outside the Groups NavigationStack
        // (GroupListView), so it would present over this screen.
        XCTAssertFalse(
            app.alerts["Something went wrong"].exists,
            "Returning from a payment handoff must not present a generic error alert."
        )
        XCTAssertFalse(
            app.alerts.staticTexts["Some balances may be stale"].exists,
            "Returning from a payment handoff must not present a stale-balance alert."
        )

        try openGroupTab("Expenses")
        try archiveCurrentGroup()
    }

    func testCreateGroupValidationRegression() throws {
        try signInIfNeeded()
        try requireGroupsSurface()
        try openCreateGroupForm()

        let submitButton = app.buttons["xBill.createGroup.submitButton"]
        XCTAssertTrue(submitButton.waitForExistence(timeout: 3), "Create button should exist.")
        XCTAssertFalse(submitButton.isEnabled, "Create button should be disabled before a group name is entered.")

        let nameField = app.textFields["e.g. Weekend Trip"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 3), "New group name field should be visible.")
        XCTAssertTrue(focusTextInput(nameField), "New group name field should accept keyboard focus.")
        nameField.typeText(uniqueName(prefix: "Validation"))

        XCTAssertTrue(submitButton.isEnabled, "Create button should enable after a valid group name is entered.")
        tapVisibleBackButton()
        XCTAssertTrue(groupSurfaceExists(timeout: 4), "Back should return to the Groups screen.")
    }

    func testExpenseFormValidationRegression() throws {
        try signInIfNeeded()

        let groupName = uniqueName(prefix: "ExpenseForm")
        try createGroup(named: groupName)
        try openGroup(named: groupName)

        let addExpenseButton = app.buttons["Add Expense"].firstMatch
        XCTAssertTrue(addExpenseButton.waitForExistence(timeout: 4), "Add Expense action should be available.")
        addExpenseButton.tap()

        XCTAssertTrue(app.staticTexts["xBill.pageHeader.title.Add Expense"].waitForExistence(timeout: 6))
        let saveButton = app.buttons["xBill.addExpense.saveButton"]
        XCTAssertTrue(saveButton.waitForExistence(timeout: 4), "Save Expense button should be visible.")
        XCTAssertFalse(saveButton.isEnabled, "Save Expense should be disabled before required fields are entered.")

        let titleField = app.textFields["xBill.addExpense.titleField"]
        XCTAssertTrue(titleField.waitForExistence(timeout: 4), "Expense title field should be visible.")
        typeInto(titleField, "Validation expense \(uniqueSuffix())")
        XCTAssertFalse(saveButton.isEnabled, "Save Expense should remain disabled without an amount.")

        let amountField = app.textFields["xBill.addExpense.amountField"]
        XCTAssertTrue(amountField.waitForExistence(timeout: 4), "Amount field should be visible.")
        typeInto(amountField, "12.34")
        XCTAssertTrue(saveButton.isEnabled, "Save Expense should enable after title and amount are entered.")

        tapVisibleBackButton()
        XCTAssertTrue(app.buttons["Group actions"].waitForExistence(timeout: 4), "Back should return to group detail.")
        launch(route: "groups")
        XCTAssertTrue(groupSurfaceExists(timeout: 8), "Validation test should return to Groups after backing out.")
    }

    func testArchiveUnarchiveRegression() throws {
        try signInIfNeeded()

        let groupName = uniqueName(prefix: "ArchiveCycle")
        try createGroup(named: groupName)
        try openGroup(named: groupName)
        try archiveCurrentGroup()

        launch(route: "groups")
        try requireGroupsSurface()
        XCTAssertTrue(groupSurfaceExists(timeout: 8), "Archiving should return to the Groups screen.")

        searchGroups(groupName)
        let archivedRow = archivedRowButton()
        XCTAssertTrue(archivedRow.waitForExistence(timeout: 4), "Archived section should be visible after archive.")
        archivedRow.tap()

        let archivedGroup = archivedGroupButton(named: groupName)
        scrollToElement(archivedGroup, maxSwipes: 4)
        XCTAssertTrue(archivedGroup.waitForExistence(timeout: 4), "Archived group should appear after expanding Archived.")
        openArchivedGroup(named: groupName)

        XCTAssertTrue(app.buttons["Group actions"].waitForExistence(timeout: 4), "Archived group detail should open.")
        app.buttons["Group actions"].tap()
        XCTAssertTrue(app.buttons["Unarchive Group"].waitForExistence(timeout: 4), "Unarchive action should be available.")
        app.buttons["Unarchive Group"].tap()
        XCTAssertTrue(app.buttons["Unarchive Group"].waitForExistence(timeout: 4), "Unarchive confirmation should appear.")
        app.buttons["Unarchive Group"].tap()

        XCTAssertTrue(groupSurfaceExists(timeout: 8), "Unarchiving should return to Groups screen.")
        XCTAssertTrue(waitForActiveGroupInGroups(named: groupName, timeout: 20), "Unarchived group should return to active list.")

        try openGroup(named: groupName)
        try archiveCurrentGroup()
        XCTAssertTrue(groupSurfaceExists(timeout: 8), "Cleanup archive should return to Groups screen.")
    }

    func testMainTabsLoadRegression() throws {
        launchMainApp(initialTab: "groups")
        try signInIfNeeded()
        dismissNotificationPromptIfNeeded()

        XCTAssertTrue(groupSurfaceExists(timeout: 8), "Groups tab should load in the main tab shell.")

        tapTab(identifier: "xBill.tab.home", label: "Home")
        dismissNotificationPromptIfNeeded()
        XCTAssertTrue(app.staticTexts["xBill.pageHeader.title.Home"].waitForExistence(timeout: 8), "Home tab should load.")

        tapTab(identifier: "xBill.tab.friends", label: "Friends")
        XCTAssertTrue(app.staticTexts["xBill.pageHeader.title.Friends"].waitForExistence(timeout: 8), "Friends tab should load.")

        tapTab(identifier: "xBill.tab.activity", label: "Recent")
        XCTAssertTrue(app.staticTexts["xBill.pageHeader.title.Recent Activity"].waitForExistence(timeout: 8), "Recent Activity tab should load.")

        tapTab(identifier: "xBill.tab.profile", label: "Profile")
        XCTAssertTrue(app.staticTexts["xBill.pageHeader.title.Profile"].waitForExistence(timeout: 8), "Profile tab should load.")

        tapTab(identifier: "xBill.tab.groups", label: "Groups")
        XCTAssertTrue(groupSurfaceExists(timeout: 8), "Groups tab should still load after tab switching.")
    }

    func testExpenseDetailCommentsRegression() throws {
        try signInIfNeeded()

        let groupName = uniqueName(prefix: "ExpenseDetail")
        let expenseTitle = "Detail expense \(uniqueSuffix())"
        let commentText = "Regression comment \(uniqueSuffix())"

        try createGroup(named: groupName)
        try openGroup(named: groupName)
        try addExpense(title: expenseTitle, amount: "18.25")
        try openExpenseDetail(title: expenseTitle)

        XCTAssertTrue(app.staticTexts[expenseTitle].waitForExistence(timeout: 6), "Expense detail title should be visible.")
        XCTAssertTrue(app.staticTexts["Split Between"].waitForExistence(timeout: 6), "Split section should be visible.")
        XCTAssertTrue(app.staticTexts["Comments"].waitForExistence(timeout: 6), "Comments section should be visible.")

        let commentField = commentFieldElement()
        XCTAssertTrue(commentField.waitForExistence(timeout: 6), "Comment field should be visible.")
        typeInto(commentField, commentText)
        postCommentButton().tap()

        XCTAssertTrue(app.staticTexts[commentText].waitForExistence(timeout: 8), "Posted comment should appear in the expense detail.")

        tapVisibleBackButton()
        XCTAssertTrue(app.buttons["Group actions"].waitForExistence(timeout: 4), "Back should return to group detail.")
        try openExpenseDetail(title: expenseTitle)
        XCTAssertTrue(app.staticTexts[commentText].waitForExistence(timeout: 8), "Posted comment should persist after reopening expense detail.")

        tapVisibleBackButton()
        try archiveCurrentGroup()
        XCTAssertTrue(groupSurfaceExists(timeout: 8), "Archiving should return to Groups screen.")
    }

    func testProfileEditAndPaymentHandleValidationRegression() throws {
        launchMainApp(initialTab: "groups")
        try signInIfNeeded()
        dismissNotificationPromptIfNeeded()

        tapTab(identifier: "xBill.tab.profile", label: "Profile")
        XCTAssertTrue(app.staticTexts["xBill.pageHeader.title.Profile"].waitForExistence(timeout: 8), "Profile tab should load.")

        let editProfile = app.buttons["Edit profile"]
        XCTAssertTrue(editProfile.waitForExistence(timeout: 8), "Edit profile action should be visible.")
        editProfile.tap()
        XCTAssertTrue(app.staticTexts["xBill.pageHeader.title.Edit Profile"].waitForExistence(timeout: 6), "Edit Profile sheet should open.")
        XCTAssertTrue(app.textFields["xBill.profile.editNameField"].waitForExistence(timeout: 6), "Edit profile name field should be visible.")
        tapVisibleBackButton()
        XCTAssertTrue(app.staticTexts["xBill.pageHeader.title.Profile"].waitForExistence(timeout: 6), "Back should dismiss Edit Profile.")

        let venmoField = app.textFields["xBill.profile.venmoField"]
        scrollToElement(venmoField)
        XCTAssertTrue(venmoField.waitForExistence(timeout: 4), "Venmo field should be available.")
        // "bad" is 3 characters; Venmo's documented minimum is 5, so this must be rejected.
        // The old copy demanded a leading "@" — PaymentHandleValidator now strips "@" when
        // present rather than requiring it, because a Venmo username does not contain one.
        typeInto(venmoField, "bad")
        let lengthMessage = app.staticTexts["Venmo handles are 5–30 characters."]
        XCTAssertTrue(lengthMessage.waitForExistence(timeout: 4), "Invalid Venmo handle should show validation.")

        // Typing up to a legal length must clear the message — otherwise the field could be
        // stuck showing an error for every input, and the assertion above would still pass.
        venmoField.typeText("die")
        XCTAssertFalse(
            lengthMessage.waitForExistence(timeout: 2),
            "A valid Venmo handle should clear the length validation message."
        )
        dismissKeyboardIfNeeded()

        let signOut = app.buttons["Sign Out"].firstMatch
        scrollToElement(signOut)
        XCTAssertTrue(signOut.waitForExistence(timeout: 6), "Sign Out row should be available.")
    }

    func testReceiptManualReviewRegression() throws {
        try signInIfNeeded()

        let groupName = uniqueName(prefix: "ReceiptManual")
        try createGroup(named: groupName)
        try openGroup(named: groupName)
        try openAddExpenseForm()

        let scanReceipt = app.buttons["xBill.addExpense.scanReceiptButton"].firstMatch
        XCTAssertTrue(scanReceipt.waitForExistence(timeout: 4), "Scan Receipt entry point should be available from Add Expense.")
        scanReceipt.tap()

        XCTAssertTrue(app.navigationBars["Scan Receipt"].waitForExistence(timeout: 6)
                      || app.staticTexts["Scan a receipt for OCR"].waitForExistence(timeout: 2),
                      "Receipt scan screen should open.")
        XCTAssertTrue(app.buttons["xBill.receiptScan.cameraButton"].waitForExistence(timeout: 4), "Camera scan action should be visible.")
        XCTAssertTrue(app.buttons["xBill.receiptScan.photoButton"].waitForExistence(timeout: 4), "Analyze photo action should be visible.")

        let manualButton = app.buttons["xBill.receiptScan.manualButton"]
        XCTAssertTrue(manualButton.waitForExistence(timeout: 4), "Manual receipt entry should be available.")
        manualButton.tap()

        XCTAssertTrue(app.navigationBars["Review Receipt"].waitForExistence(timeout: 6), "Manual receipt review should open.")
        XCTAssertTrue(app.textFields["xBill.receiptReview.merchantField"].waitForExistence(timeout: 4), "Receipt merchant field should be editable.")
        XCTAssertTrue(app.textFields["xBill.receiptReview.totalField"].waitForExistence(timeout: 4), "Receipt total field should be editable.")
        XCTAssertTrue(app.buttons["xBill.receiptReview.addItemButton"].waitForExistence(timeout: 4), "Receipt review should allow adding items.")
        XCTAssertTrue(app.buttons["xBill.receiptReview.useSplitsButton"].waitForExistence(timeout: 4), "Receipt review should expose split confirmation.")

        tapVisibleBackButton()
        tapCancelIfPossible()
        XCTAssertTrue(app.staticTexts["xBill.pageHeader.title.Add Expense"].waitForExistence(timeout: 4)
                      || app.buttons["Group actions"].waitForExistence(timeout: 2),
                      "Canceling receipt review should return to the expense or group flow.")
    }

    func testSplitModeControlsRegression() throws {
        try signInIfNeeded()

        let groupName = uniqueName(prefix: "SplitModes")
        try createGroup(named: groupName)
        try openGroup(named: groupName)
        try openAddExpenseForm()

        let titleField = app.textFields["xBill.addExpense.titleField"]
        XCTAssertTrue(titleField.waitForExistence(timeout: 4), "Expense title field should be visible.")
        typeInto(titleField, "Split mode validation \(uniqueSuffix())")

        let amountField = app.textFields["xBill.addExpense.amountField"]
        XCTAssertTrue(amountField.waitForExistence(timeout: 4), "Amount field should be visible.")
        typeInto(amountField, "30.00")
        dismissKeyboardIfNeeded()

        XCTAssertTrue(app.buttons["Equal"].waitForExistence(timeout: 4), "Equal split segment should be visible.")
        XCTAssertTrue(app.buttons["Exact"].waitForExistence(timeout: 4), "Exact split segment should be visible.")
        XCTAssertTrue(app.buttons["By %"].waitForExistence(timeout: 4), "Percentage split segment should be visible.")
        XCTAssertTrue(app.buttons["Shares"].waitForExistence(timeout: 4), "Shares split segment should be visible.")

        app.buttons["Exact"].tap()
        let exactField = app.textFields.matching(NSPredicate(format: "identifier BEGINSWITH %@", "xBill.addExpense.exactAmountField.")).firstMatch
        XCTAssertTrue(exactField.waitForExistence(timeout: 4), "Exact split mode should show amount entry fields.")

        app.buttons["Shares"].tap()
        let increaseShares = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "xBill.addExpense.increaseShares.")).firstMatch
        XCTAssertTrue(increaseShares.waitForExistence(timeout: 4), "Shares split mode should show share steppers.")

        app.buttons["By %"].tap()
        XCTAssertTrue(app.buttons["xBill.addExpense.saveButton"].waitForExistence(timeout: 4), "Percentage split mode should keep the save action available.")

        tapVisibleBackButton()
        XCTAssertTrue(app.buttons["Group actions"].waitForExistence(timeout: 4), "Back should dismiss Add Expense after split-mode validation.")
    }

    /// Swipes well past the end of a scroll view and asserts that **something is still rendered**.
    ///
    /// Deliberately not "a named anchor is still visible". A screen with genuinely long content —
    /// the test account has 33 groups — legitimately scrolls its header away, and an anchor check
    /// reports that as a failure. Two earlier versions of this probe made exactly that mistake:
    /// one tracked a single element's Y (it leaves the accessibility snapshot), one matched
    /// top-of-screen identifiers (they leave the screen).
    ///
    /// The signal that separates the defect: a correctly-sized scroll view stops at its content
    /// and something remains on screen; one that over-reports its height scrolls into **blank
    /// space**, where nothing is rendered at all.
    private func assertScrollSettles(screen: String,
                                     file: StaticString = #filePath, line: UInt = #line) {
        for _ in 0..<8 { app.scrollViews.firstMatch.swipeUp(velocity: .fast) }

        let window = app.windows.element(boundBy: 0).frame
        func visible(_ q: XCUIElementQuery) -> Int {
            q.allElementsBoundByIndex.filter {
                $0.exists && $0.frame.height > 0 && $0.frame.width > 0 && $0.frame.intersects(window)
            }.count
        }
        let rendered = visible(app.staticTexts) + visible(app.buttons)
                     + visible(app.textFields) + visible(app.images)

        XCTAssertGreaterThan(rendered, 0, """
            \(screen) scrolled into blank space: after swiping past the end, nothing is rendered.
            The scroll view is reporting more height than its content has.
            """, file: file, line: line)
    }

    /// Add Friend on its own, reached directly rather than by walking the tab bar.
    ///
    /// The combined sweep kept breaking on tab navigation before it got here, and its first
    /// version skipped Add Friend silently. Reported still broken by the owner after UI-01, so it
    /// gets a probe that cannot skip and cannot be stranded by an earlier step.
    func testAddFriendStopsScrollingAtItsContentHeight() throws {
        // Same entry as `testMainTabsLoadRegression`, which is the navigation known to work here:
        // launch on groups, sign in, then one `tapTab`. A direct `initialTab: "friends"` launch did
        // not land on the tab, and a long tapTab chain broke midway — both leave the probe unable
        // to reach its screen, which is how Add Friend went unchecked to begin with.
        launchMainApp(initialTab: "groups")
        try signInIfNeeded()
        dismissNotificationPromptIfNeeded()
        tapTab(identifier: "xBill.tab.friends", label: "Friends")

        // Report what IS on screen when the header does not arrive. The same assertion — same
        // identifier, tighter 8s timeout — passes in
        // `testAllTabScreensStopScrollingAtTheirContentHeight`, so the screen itself is fine and
        // the question is what this entry path lands on instead. Four hypotheses were proposed
        // and disproved from run logs alone (a permission sheet, the route harness, a header
        // behind a loading branch, a slow cold start); none survived. A probe that fails without
        // saying what it saw is what made that possible. 20s, so slowness and a wrong screen are
        // distinguishable rather than conflated.
        if !app.staticTexts["xBill.pageHeader.title.Friends"].waitForExistence(timeout: 20) {
            let describe: (XCUIElement) -> String = {
                $0.identifier.isEmpty ? "<\($0.label)>" : $0.identifier
            }
            let titles = app.staticTexts.allElementsBoundByIndex.prefix(30)
                .map(describe).joined(separator: ", ")
            let buttons = app.buttons.allElementsBoundByIndex.prefix(30)
                .map(describe).joined(separator: ", ")
            XCTFail("Friends tab did not load. staticTexts: [\(titles)] buttons: [\(buttons)]")
            return
        }

        let addFriend = app.buttons["xBill.friends.addButton"]
        if !addFriend.waitForExistence(timeout: 8) {
            // Report what IS there. A probe that fails without saying what it saw sends the next
            // run back to guessing, which is how this screen went unchecked in the first place.
            let ids = app.buttons.allElementsBoundByIndex
                .prefix(25).map { "\($0.identifier)|\($0.label)" }.joined(separator: ", ")
            XCTFail("Add Friend entry point not found. Buttons on screen: [\(ids)]")
            return
        }
        addFriend.tap()
        XCTAssertTrue(app.buttons["xBill.addFriend.importContactsButton"].waitForExistence(timeout: 10),
                      "Add Friend did not open.")

        assertScrollSettles(screen: "Add Friend")

        // Stronger than "something is rendered". Add Friend is a SHORT screen — about one and a
        // half screenfuls — so once it reaches its end the bottom content must still be on screen.
        // The weaker check passed here while the owner was watching it scroll into blank space on
        // a device, which means a single surviving element (sheet chrome, a stray label) is enough
        // to satisfy it. On a short screen, name the row that must remain.
        let importRow = app.buttons["xBill.addFriend.importContactsButton"]
        let searchField = app.textFields["xBill.addFriend.searchField"]
        XCTAssertTrue(importRow.exists || searchField.exists, """
            Add Friend scrolled past its own content: neither the search field nor the
            Import from Contacts row is on screen after swiping to the end. On a screen this
            short both should still be reachable.
            """)
    }

    /// UI-01 across **every** screen on the shared scroll container.
    ///
    /// The first sweep probed three screens and the summary claimed "the other nine were checked".
    /// They were not — Add Friend, Friends, Groups, Activity and Profile had never been run. One
    /// test now covers the set, so a coverage claim and its evidence cannot come apart again.
    func testAllTabScreensStopScrollingAtTheirContentHeight() throws {
        // `xBill.uitest.tab.*` does not exist (UIT-02); the real ids are `xBill.tab.*`, and the
        // Activity tab's label is "Recent".
        launchMainApp(initialTab: "groups")
        try signInIfNeeded()
        dismissNotificationPromptIfNeeded()

        XCTAssertTrue(groupSurfaceExists(timeout: 8), "Groups tab should load.")
        assertScrollSettles(screen: "Groups")

        tapTab(identifier: "xBill.tab.home", label: "Home")
        dismissNotificationPromptIfNeeded()
        XCTAssertTrue(app.staticTexts["xBill.pageHeader.title.Home"].waitForExistence(timeout: 8))
        assertScrollSettles(screen: "Home")

        tapTab(identifier: "xBill.tab.friends", label: "Friends")
        XCTAssertTrue(app.staticTexts["xBill.pageHeader.title.Friends"].waitForExistence(timeout: 8))
        assertScrollSettles(screen: "Friends")

        tapTab(identifier: "xBill.tab.activity", label: "Recent")
        XCTAssertTrue(app.staticTexts["xBill.pageHeader.title.Recent Activity"].waitForExistence(timeout: 8))
        assertScrollSettles(screen: "Recent Activity")

        tapTab(identifier: "xBill.tab.profile", label: "Profile")
        XCTAssertTrue(app.staticTexts["xBill.pageHeader.title.Profile"].waitForExistence(timeout: 8))
        assertScrollSettles(screen: "Profile")

        // Add Friend last: it is a sheet, and a dismissal that does not fully settle stranded the
        // remaining tab navigation when this ran earlier in the sequence.
        //
        // ⚠️ Every step here ASSERTS. The first version wrapped the whole block in
        // `for … where candidate.exists` and an `if …`, so when the identifier turned out not to
        // exist the body never ran, no assertion was made, and the suite reported Add Friend as
        // passing having never opened it. **A probe that can silently skip is not coverage.**
        tapTab(identifier: "xBill.tab.friends", label: "Friends")
        let addFriend = app.buttons["xBill.friends.addButton"]
        XCTAssertTrue(addFriend.waitForExistence(timeout: 6),
                      "Add Friend entry point not found — the probe cannot skip silently.")
        addFriend.tap()
        XCTAssertTrue(app.buttons["xBill.addFriend.importContactsButton"].waitForExistence(timeout: 8),
                      "Add Friend sheet did not open.")
        assertScrollSettles(screen: "Add Friend")
        dismissSheetIfPossible()
    }

    /// UI-01 swept to the other screen carrying the same icon grid inside the same container.
    /// Manage Group was the one reported; this asserts the sibling is not quietly doing it too.
    func testCreateGroupStopsScrollingAtItsContentHeight() throws {
        try signInIfNeeded()

        let create = app.buttons["xBill.groups.createButton"]
        XCTAssertTrue(create.waitForExistence(timeout: 8), "Create Group action should be visible.")
        create.tap()
        // `submitButton` is the only identifier this screen actually carries; the name field is
        // matched by placeholder, as the existing create-group tests do.
        let submit = app.buttons["xBill.createGroup.submitButton"]
        XCTAssertTrue(submit.waitForExistence(timeout: 6), "Create Group should open.")

        assertScrollSettles(screen: "Create Group")
    }

    /// "Manage Group scrolls endlessly." The screen holds three short sections and a 10-icon
    /// grid — about one screenful — yet it keeps scrolling.
    ///
    /// This **measures** rather than reasons: swipe well past the end and record where a known
    /// element lands each time. A scroll view sized to its content settles and the position stops
    /// changing; one that believes its content is taller keeps travelling.
    func testManageGroupStopsScrollingAtItsContentHeight() throws {
        try signInIfNeeded()

        let groupName = uniqueName(prefix: "ScrollProbe")
        try createGroup(named: groupName)
        try openGroup(named: groupName)

        let manage = app.buttons["xBill.group.manageButton"]
        XCTAssertTrue(manage.waitForExistence(timeout: 6), "Manage action should be visible.")
        manage.tap()

        let nameField = app.textFields["xBill.groupSettings.nameField"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 6), "Manage Group should open.")

        let scroll = app.scrollViews.firstMatch
        XCTAssertTrue(scroll.waitForExistence(timeout: 4), "Manage Group should present a scroll view.")

        // Content on this screen is roughly one screenful, so two or three swipes reach the end.
        // Swipe far past that: a correctly-sized scroll view refuses to travel further and its
        // bottom content stays on screen. One that over-reports its height scrolls into blank
        // space, which is exactly what "scrolls endlessly" looks like.
        for _ in 0..<8 { app.scrollViews.firstMatch.swipeUp(velocity: .fast) }

        let anchors = ["xBill.groupSettings.inviteLinkButton",
                       "xBill.groupSettings.inviteEmailButton",
                       "xBill.groupSettings.nameField"]
        let stillVisible = anchors.contains { id in
            app.buttons[id].exists || app.textFields[id].exists || app.staticTexts[id].exists
        }
        let membersVisible = app.staticTexts["Members"].exists

        XCTAssertTrue(stillVisible || membersVisible, """
            After scrolling past the end of Manage Group, none of its content is on screen —
            the view scrolled into blank space. Content is three short sections and a 10-icon
            grid, so the scroll view is reporting a height far larger than it has.
            """)
    }

    func testGroupSettingsInviteAndCurrencyLockRegression() throws {
        try signInIfNeeded()

        let groupName = uniqueName(prefix: "GroupSettings")
        try createGroup(named: groupName)
        try openGroup(named: groupName)

        let manageButton = app.buttons["xBill.group.manageButton"]
        XCTAssertTrue(manageButton.waitForExistence(timeout: 4), "Manage action should be visible on group detail.")
        manageButton.tap()

        XCTAssertTrue(app.staticTexts["xBill.pageHeader.title.Manage Group"].waitForExistence(timeout: 6)
                      || app.navigationBars["Manage Group"].waitForExistence(timeout: 2),
                      "Manage Group sheet should open.")
        XCTAssertTrue(app.textFields["xBill.groupSettings.nameField"].waitForExistence(timeout: 4), "Group name should be editable.")
        XCTAssertTrue(app.buttons["xBill.groupSettings.inviteEmailButton"].waitForExistence(timeout: 4), "Invite by Email action should be visible.")
        XCTAssertTrue(app.buttons["xBill.groupSettings.inviteLinkButton"].waitForExistence(timeout: 4), "Invite Link action should be visible.")

        app.buttons["xBill.groupSettings.inviteEmailButton"].tap()
        XCTAssertTrue(app.navigationBars["Invite Members"].waitForExistence(timeout: 6), "Invite Members sheet should open.")
        tapCancelIfPossible()

        app.buttons["xBill.groupSettings.inviteLinkButton"].tap()
        XCTAssertTrue(app.navigationBars["Invite via Link"].waitForExistence(timeout: 6), "Invite Link sheet should open.")
        tapVisibleBackButton()

        tapVisibleBackButton()
        XCTAssertTrue(app.buttons["Group actions"].waitForExistence(timeout: 4), "Back should dismiss Manage Group.")

        try addExpense(title: "Currency lock \(uniqueSuffix())", amount: "5.00")
        XCTAssertTrue(app.buttons["xBill.group.manageButton"].waitForExistence(timeout: 4), "Manage action should be visible after adding an expense.")
        app.buttons["xBill.group.manageButton"].tap()
        XCTAssertTrue(app.staticTexts["xBill.pageHeader.title.Manage Group"].waitForExistence(timeout: 6)
                      || app.navigationBars["Manage Group"].waitForExistence(timeout: 2),
                      "Manage Group sheet should reopen after adding an expense.")
        let currencyLockedMessage = app.staticTexts["xBill.groupSettings.currencyLockedMessage"]
        scrollToElement(currencyLockedMessage, maxSwipes: 3)
        XCTAssertTrue(currencyLockedMessage.waitForExistence(timeout: 6),
                      "Currency lock explanation should appear after the first expense.")
        tapVisibleBackButton()
        try archiveCurrentGroup()
    }

    func testSettleUpAndActivitySurfacesRegression() throws {
        launch(route: "groups")
        try signInIfNeeded()
        dismissNotificationPromptIfNeeded()

        let groupName = uniqueName(prefix: "SettleSurface")
        try createGroup(named: groupName)
        try openGroup(named: groupName)

        try openGroupTab("Settle Up")
        XCTAssertTrue(app.staticTexts["All Settled!"].waitForExistence(timeout: 6)
                      || app.staticTexts["All Settled Up!"].waitForExistence(timeout: 0.5)
                      || app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "xBill.settleUp.recordPaymentButton.")).firstMatch.waitForExistence(timeout: 2),
                      "Settle Up tab should show either empty state or settlement actions.")

        launchMainApp(initialTab: "groups")
        dismissNotificationPromptIfNeeded()

        tapTab(identifier: "xBill.tab.activity", label: "Recent")
        XCTAssertTrue(app.staticTexts["xBill.pageHeader.title.Recent Activity"].waitForExistence(timeout: 8), "Recent Activity tab should load.")
        let activityFilter = app.otherElements["xBill.activity.filterControl"]
        guard activityFilter.waitForExistence(timeout: 4) || app.buttons["All"].waitForExistence(timeout: 0.5) else {
            XCTAssertTrue(app.staticTexts["No Activity Yet"].waitForExistence(timeout: 4), "Empty Activity state should be visible when there are no items.")
            return
        }

        XCTAssertTrue(app.buttons["Unread"].waitForExistence(timeout: 4), "Activity Unread filter should be visible when Activity has items.")
        app.buttons["Unread"].tap()
        XCTAssertTrue(app.staticTexts["All Caught Up"].waitForExistence(timeout: 4)
                      || app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "xBill.activity.item.")).firstMatch.waitForExistence(timeout: 2)
                      || app.buttons["xBill.activity.markAllReadButton"].waitForExistence(timeout: 2),
                      "Unread Activity should show an empty state or unread items.")
    }

    /// Settle Up against a group that actually carries a debt.
    ///
    /// `testSettleUpAndActivitySurfacesRegression` above creates a fresh, single-member group, so
    /// it can only ever assert the "All Settled Up!" empty state — a single-member group cannot
    /// hold a debt. That left the entire settlements ledger with no UI coverage: none of the four
    /// defects found by device testing on 2026-08-01 (unnamed parties, an `8` prefill where
    /// `8.00` was required, unstable row identity, and a crash on delete) was reachable from this
    /// suite. This test uses the multi-member `SeedLedger-Regression` fixture so all three row
    /// kinds and both sides of the delete gate are on screen at once.
    ///
    /// Read-only by construction: it opens the Record Payment sheet and cancels. Recording would
    /// mutate the fixture and make the next run start from a different balance.
    func testSettleUpLedgerRegression() throws {
        launch(route: "groups")
        try signInIfNeeded()
        dismissNotificationPromptIfNeeded()

        let fixture = "SeedLedger-Regression"
        guard activeGroupButton(named: fixture).waitForExistence(timeout: 8) else {
            return XCTFail("""
                Fixture group "\(fixture)" is missing. The settlements-ledger UI coverage needs a \
                multi-member group with a real debt; create it with:
                  supabase db query --file scripts/seed-ledger-regression-group.sql --linked
                Failing rather than skipping, matching how this suite treats absent credentials.
                """)
        }
        // Filter the list first. Every other test opens a group it just created, which lands at
        // the top; this fixture is a long-lived group further down, where the row can exist in
        // the hierarchy (so `waitForExistence` passes) while being off-screen and not hittable,
        // so the tap silently fails to open anything.
        searchGroups(fixture)
        try openGroup(named: fixture)
        try openGroupTab("Settle Up")

        // A debt the account is party to: the button exists because migration 041's INSERT policy
        // admits either party.
        // `descendants(matching: .any)`, not `app.buttons`: `.accessibilityIdentifier` on a
        // composite SwiftUI view can land on a wrapper element rather than the inner Button, so
        // an element-type-specific query misses it. The pre-existing suite only ever used this
        // predicate as a fallback against an empty group, so it never had to match anything and
        // the mismatch stayed hidden.
        let recordButton = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "xBill.settleUp.recordPaymentButton."))
            .firstMatch
        if !recordButton.waitForExistence(timeout: 12) {
            XCTFail("""
                A debt the signed-in account is party to should offer Record Payment, but no                 element carried that identifier. Settle Up tree follows:
                \(app.debugDescription)
                """)
            return
        }

        // A debt between two OTHER members: no button, and a caption saying why. Before this the
        // row was simply dimmed with no explanation, which reads as a broken button.
        let nonPartyCaption = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "xBill.settleUp.nonPartyCaption."))
            .firstMatch
        XCTAssertTrue(nonPartyCaption.waitForExistence(timeout: 4),
                      "A debt between two other members should explain why it cannot be recorded.")

        // Recent Payments is populated, so the ledger's history surface is exercised too.
        let historyRow = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "xBill.paymentHistory.row."))
            .firstMatch
        XCTAssertTrue(historyRow.waitForExistence(timeout: 4),
                      "Recorded payments should be listed under Recent Payments.")

        recordButton.tap()

        let amountField = app.textFields["xBill.recordPayment.amountField"]
        XCTAssertTrue(amountField.waitForExistence(timeout: 6), "Record Payment sheet should open.")

        // The regression that shipped to a device: the sheet prefilled via
        // `NSDecimalNumber.stringValue`, which drops trailing zeros, so an $8.00 debt appeared as
        // "8". Same behaviour made PayPal.Me ignore a settlement amount. Assert the shape, not a
        // specific figure, so the test survives a fixture whose balances change.
        let prefill = (amountField.value as? String) ?? ""
        XCTAssertTrue(
            prefill.range(of: #"^\d+\.\d{2}$"#, options: .regularExpression) != nil,
            "Prefilled amount must carry exactly two decimals; got \"\(prefill)\"."
        )

        XCTAssertTrue(app.buttons["xBill.recordPayment.confirmButton"].exists,
                      "Record Payment sheet should offer a confirm action.")

        // Cancel — see the read-only note above.
        let cancel = app.buttons["Cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 4), "Record Payment sheet should be cancellable.")
        cancel.tap()
        XCTAssertTrue(recordButton.waitForExistence(timeout: 6),
                      "Cancelling should return to Settle Up with the debt intact.")
    }

    /// The ledger's **write** path: recording a payment moves real money.
    ///
    /// `testSettleUpLedgerRegression` covers the settle-up surfaces read-only. This asserts that
    /// a recorded payment actually reduces the debt by exactly the amount paid — a *partial*
    /// payment, which the old `splits.is_settled` boolean could not represent at all (REV-02),
    /// and which shipped with no automated coverage.
    ///
    /// **Deliberately one-way.** Deleting a settlement is only reachable through a SwiftUI List
    /// swipe action, and XCUITest cannot open those here: the rows are not exposed as cells
    /// (settle-up rows appear as `Other`, a payment row as `StaticText`), so neither
    /// `swipeLeft()` nor an element- or window-level drag reaches the row. Eight approaches were
    /// tried and the database confirmed the delete never fired. So this test records and does not
    /// clean up after itself; `scripts/reset-ledger-regression-fixture.sql` restores the fixture
    /// and `run-coverage.sh regression-ui` runs it after every pass.
    ///
    /// A negative assertion for the delete gate was written and then **removed**: with swipes
    /// never opening, `XCTAssertFalse(deleteButton.exists)` passed unconditionally. A green check
    /// that cannot fail is worse than a missing one — see UIT-01, found the same day.
    func testSettleUpLedgerWriteRegression() throws {
        launch(route: "groups")
        try signInIfNeeded()
        dismissNotificationPromptIfNeeded()

        let fixture = "SeedLedger-Regression"
        guard activeGroupButton(named: fixture).waitForExistence(timeout: 8) else {
            return XCTFail("""
                Fixture group "\(fixture)" is missing. Create it with:
                  supabase db query --file scripts/seed-ledger-regression-group.sql --linked
                """)
        }

        searchGroups(fixture)
        try openGroup(named: fixture)
        try openGroupTab("Settle Up")

        // The row where the signed-in account is the CREDITOR — the REV-01 path, impossible to
        // record before migration 041 because RLS on `splits` admitted only the debtor.
        let creditorRow = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                                  "xBill.settleUp.suggestionRow.", "Bob Patel owes"))
            .firstMatch
        XCTAssertTrue(creditorRow.waitForExistence(timeout: 10), "Fixture should show a debt owed to this account.")
        XCTAssertTrue(waitForLabel(creditorRow, toContain: "$8.00", timeout: 10),
                      """
                      Fixture must start at $8.00; got \(creditorRow.label). A previous run left a \
                      payment behind — run scripts/reset-ledger-regression-fixture.sql.
                      """)

        let suffix = creditorRow.identifier.replacingOccurrences(
            of: "xBill.settleUp.suggestionRow.", with: "")
        let recordButton = app.descendants(matching: .any)["xBill.settleUp.recordPaymentButton.\(suffix)"]
        XCTAssertTrue(recordButton.waitForExistence(timeout: 4), "Creditor row should offer Record Payment.")
        recordButton.tap()

        // --- WRITE ---
        let amountField = app.textFields["xBill.recordPayment.amountField"]
        XCTAssertTrue(amountField.waitForExistence(timeout: 6), "Record Payment sheet should open.")
        amountField.tap()
        if let existing = amountField.value as? String, !existing.isEmpty {
            amountField.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: existing.count))
        }
        amountField.typeText("1.23")
        app.buttons["xBill.recordPayment.confirmButton"].tap()

        // The debt must fall by exactly the amount paid, and the remainder stays actionable.
        XCTAssertTrue(waitForLabel(creditorRow, toContain: "$6.77", timeout: 12),
                      "$8.00 minus a $1.23 payment must render as $6.77 — the partial-payment path.")

        // The payment is recorded in history, attributed to this account.
        let paymentRow = paymentHistoryRow(containing: "$1.23")
        XCTAssertTrue(scrollUntilHittable(paymentRow), "The recorded payment should appear under Recent Payments.")
        XCTAssertTrue(paymentRow.label.contains("recorded by"), "History must show who recorded the payment.")

        // Delete is NOT asserted here — see UIT-06. `.swipeActions` and `.contextMenu` on
        // these rows cannot be opened from XCUITest (twelve approaches tried; the database
        // confirmed the delete never fired), so any assertion about it would pass without
        // testing anything. That is the UIT-01 defect, and a green check that cannot fail is
        // worse than a missing one. Deletion is covered by device testing only.
    }

    /// The recorder-only delete gate, both directions — UIT-06.
    ///
    /// This is what migration 041's DELETE policy enforces (`recorded_by = auth.uid()`), and it is
    /// the whole point of the ledger's audit trail: you may undo your own record of a payment and
    /// not someone else's. It was device-only until now because SwiftUI exposes these rows as
    /// unnamed cells, so every gesture aimed at the visible label missed the cell that owns the
    /// swipe actions.
    ///
    /// Read-only: it opens the swipe on both rows and asserts which offers Delete, then cancels.
    /// It never deletes, so the fixture's balances are untouched.
    func testPaymentDeleteGateRegression() throws {
        launch(route: "groups")
        try signInIfNeeded()
        dismissNotificationPromptIfNeeded()

        let fixture = "SeedLedger-Regression"
        guard activeGroupButton(named: fixture).waitForExistence(timeout: 8) else {
            return XCTFail("""
                Fixture group "\(fixture)" is missing. Create it with:
                  supabase db query --file scripts/seed-ledger-regression-group.sql --linked
                """)
        }
        searchGroups(fixture)
        try openGroup(named: fixture)
        try openGroupTab("Settle Up")

        // A payment THIS account recorded — RLS permits deleting it, so the UI must offer it.
        // Keyed on the fixture's amounts, which are unique and stable: $2.00 was recorded by
        // this account, $3.00 by Alice Chen. The recorder is then asserted from the row's own
        // label, so the test still fails loudly if the fixture is ever reshaped.
        let mine = paymentHistoryRow(containing: "$2.00")
        XCTAssertTrue(scrollUntilHittable(mine), "The fixture should list the $2.00 payment.")
        XCTAssertTrue(mine.label.contains("recorded by xbill.uitest"),
                      "The $2.00 payment should be recorded by this account; got: \(mine.label)")
        let myCell = try XCTUnwrap(cellContaining(mine), "Every history row sits in a List cell.")
        myCell.swipeLeft()
        XCTAssertTrue(app.buttons["Delete"].waitForExistence(timeout: 4),
                      "A payment this account recorded must offer Delete.")
        myCell.swipeRight()
        XCTAssertFalse(app.buttons["Delete"].waitForExistence(timeout: 2), "The swipe should close again.")

        // A payment ANOTHER member recorded — RLS would refuse the delete, so the UI must not
        // offer it. Offering an action the database rejects is the REV-01 mistake this whole
        // branch exists to remove.
        let theirs = paymentHistoryRow(containing: "$3.00")
        XCTAssertTrue(scrollUntilHittable(theirs), "The fixture should list the $3.00 payment.")
        XCTAssertTrue(theirs.label.contains("recorded by Alice Chen"),
                      "The $3.00 payment should be recorded by Alice Chen; got: \(theirs.label)")
        let theirCell = try XCTUnwrap(cellContaining(theirs), "Every history row sits in a List cell.")
        theirCell.swipeLeft()
        XCTAssertFalse(app.buttons["Delete"].waitForExistence(timeout: 3),
                       "A payment recorded by another member must NOT offer Delete.")
    }

    func testProfileQRCodeAndAccountCancelRegression() throws {
        launchMainApp(initialTab: "groups")
        try signInIfNeeded()
        dismissNotificationPromptIfNeeded()

        tapTab(identifier: "xBill.tab.profile", label: "Profile")
        XCTAssertTrue(app.staticTexts["xBill.pageHeader.title.Profile"].waitForExistence(timeout: 8), "Profile tab should load.")

        let qrButton = app.buttons["xBill.profile.showQRCodeButton"]
        XCTAssertTrue(qrButton.waitForExistence(timeout: 6), "Profile QR action should be visible.")
        qrButton.tap()
        XCTAssertTrue(app.staticTexts["xBill.pageHeader.title.My QR Code"].waitForExistence(timeout: 6)
                      || app.navigationBars["My QR Code"].waitForExistence(timeout: 2),
                      "My QR Code screen should open.")
        XCTAssertTrue(app.otherElements["xBill.profile.qrCodeCard"].waitForExistence(timeout: 6)
                      || app.otherElements["xBill.profile.qrIllustration"].waitForExistence(timeout: 2),
                      "QR surface should render.")
        tapVisibleBackButton()

        let deleteAccount = app.buttons["xBill.profile.deleteAccountButton"]
        scrollToElement(deleteAccount, maxSwipes: 8)
        XCTAssertTrue(deleteAccount.waitForExistence(timeout: 6), "Delete account action should be visible.")
        deleteAccount.tap()
        XCTAssertTrue(app.buttons["Delete account"].waitForExistence(timeout: 4)
                      || app.staticTexts["Delete your account?"].waitForExistence(timeout: 2),
                      "Delete account confirmation should appear.")
        tapCancelIfPossible()

        let signOut = app.buttons["xBill.profile.signOutButton"]
        scrollToElement(signOut, maxSwipes: 8)
        XCTAssertTrue(signOut.waitForExistence(timeout: 6), "Sign Out action should be visible.")
        signOut.tap()
        XCTAssertTrue(app.buttons["Sign Out"].waitForExistence(timeout: 4), "Sign Out confirmation should appear.")
        tapCancelIfPossible()
        XCTAssertTrue(app.staticTexts["xBill.pageHeader.title.Profile"].waitForExistence(timeout: 4), "Canceling account actions should leave Profile open.")
    }

    func testFriendsAddSearchRegression() throws {
        launchMainApp(initialTab: "groups")
        try signInIfNeeded()
        dismissNotificationPromptIfNeeded()

        tapTab(identifier: "xBill.tab.friends", label: "Friends")
        XCTAssertTrue(app.staticTexts["xBill.pageHeader.title.Friends"].waitForExistence(timeout: 8), "Friends tab should load.")

        let addFriend = app.buttons["Add Friend"].firstMatch
        XCTAssertTrue(addFriend.waitForExistence(timeout: 8), "Add Friend action should be available.")
        addFriend.tap()
        XCTAssertTrue(app.staticTexts["xBill.pageHeader.title.Add Friend"].waitForExistence(timeout: 8), "Add Friend sheet should open.")

        let search = app.textFields["xBill.addFriend.searchField"]
        XCTAssertTrue(search.waitForExistence(timeout: 6), "Add Friend search field should be visible.")
        typeInto(search, "nobody-\(uniqueSuffix())@example.invalid")

        XCTAssertTrue(app.staticTexts["No matching friends"].waitForExistence(timeout: 8), "No-results state should appear for an impossible search.")
        XCTAssertTrue(app.buttons["xBill.addFriend.importContactsButton"].waitForExistence(timeout: 4), "Import Contacts action should be visible.")

        dismissKeyboardIfNeeded()
    }

    func testAuthValidationRegression() throws {
        launchSignedOut()

        XCTAssertTrue(app.staticTexts["xBill"].waitForExistence(timeout: 8), "Signed-out launch should show the auth screen.")
        app.buttons["Continue with Email"].firstMatch.tap()

        let submitButton = app.buttons["xBill.emailAuth.submitButton"]
        XCTAssertTrue(submitButton.waitForExistence(timeout: 8), "Email auth form should be visible.")
        XCTAssertFalse(submitButton.isEnabled, "Sign In should be disabled with empty fields.")

        let emailField = app.textFields["xBill.emailAuth.emailField"]
        XCTAssertTrue(emailField.waitForExistence(timeout: 4), "Email field should be visible.")
        typeInto(emailField, "invalid-email")

        let passwordField = app.secureTextFields["xBill.emailAuth.passwordField"]
        XCTAssertTrue(passwordField.waitForExistence(timeout: 4), "Password field should be visible.")
        typeInto(passwordField, "short")
        XCTAssertFalse(submitButton.isEnabled, "Sign In should remain disabled for invalid email and short password.")

        app.buttons["xBill.emailAuth.forgotPasswordButton"].tap()
        XCTAssertTrue(app.staticTexts["Reset your password"].waitForExistence(timeout: 6), "Forgot Password sheet should open.")
        dismissSheetIfPossible()

        app.buttons["xBill.emailAuth.toggleModeButton"].tap()
        XCTAssertTrue(app.staticTexts["xBill.pageHeader.title.Create Account"].waitForExistence(timeout: 6), "Create Account mode should open.")

        let confirmField = app.secureTextFields["xBill.emailAuth.confirmPasswordField"]
        XCTAssertTrue(confirmField.waitForExistence(timeout: 4), "Confirm password field should be visible in sign-up mode.")
        typeInto(confirmField, "different-password")
        XCTAssertTrue(app.staticTexts["Passwords don't match."].waitForExistence(timeout: 4), "Password mismatch validation should appear.")
    }

    // MARK: - Launch

    private func launch(route: String) {
        app.terminate()
        app.launchArguments = [
            "--uitesting",
            "--uitest-route", route,
            "-XBILL_UITEST_ROUTE", route
        ]
        app.launchEnvironment["XBILL_UITESTING"] = "1"
        app.launchEnvironment["XBILL_UITEST_ROUTE"] = route
        app.launch()
    }

    private func launchSignedOut() {
        app.terminate()
        app.launchArguments = ["--uitesting", "--reset-state"]
        app.launchEnvironment["XBILL_UITESTING"] = "1"
        app.launch()
    }

    private func launchMainApp(initialTab: String, forceOffline: Bool = false) {
        app.terminate()
        // `--force-offline` (DEBUG) pins NetworkMonitor.isConnected to false; see NetworkMonitor.
        app.launchArguments = forceOffline ? ["--force-offline"] : []
        app.launchEnvironment = [
            "XBILL_INITIAL_TAB": initialTab
        ]
        app.launch()
    }

    // MARK: - Auth

    private func signInIfNeeded() throws {
        if groupSurfaceExists(timeout: 4) { return }
        tapGroupsTabIfPossible()
        if groupSurfaceExists(timeout: 4) { return }

        guard let email = testCredential(named: "XBILL_TEST_EMAIL"),
              let password = testCredential(named: "XBILL_TEST_PASSWORD") else {
            XCTFail("Set XBILL_TEST_EMAIL and XBILL_TEST_PASSWORD to run authenticated regression tests.")
            throw RegressionFailure()
        }

        for _ in 0..<2 {
            launchSignedOut()
            try submitEmailSignIn(email: email, password: password)
            if waitForSignedInGroupsSurface() {
                return
            }
        }

        XCTFail("Signed-in Groups surface should load.")
        throw RegressionFailure()
    }

    private func submitEmailSignIn(email: String, password: String) throws {
        let emailButton = app.buttons["Continue with Email"].firstMatch
        if emailButton.waitForExistence(timeout: 8) {
            XCTAssertTrue(tapElement(emailButton), "Continue with Email should be tappable.")
        }

        if app.staticTexts["xBill.pageHeader.title.Create Account"].waitForExistence(timeout: 1) {
            XCTAssertTrue(tapElement(app.buttons["xBill.emailAuth.toggleModeButton"]),
                          "Email auth mode toggle should be tappable.")
        }

        let submitButton = app.buttons["xBill.emailAuth.submitButton"]
        XCTAssertTrue(submitButton.waitForExistence(timeout: 8), "Email auth form should be visible.")

        let emailField = app.textFields["xBill.emailAuth.emailField"].exists
            ? app.textFields["xBill.emailAuth.emailField"]
            : app.textFields["you@example.com"]
        XCTAssertTrue(emailField.waitForExistence(timeout: 4), "Email field should be visible.")
        clearAndType(email, into: emailField)

        let passwordField = app.secureTextFields["xBill.emailAuth.passwordField"].exists
            ? app.secureTextFields["xBill.emailAuth.passwordField"]
            : app.secureTextFields["Min. 8 characters"]
        XCTAssertTrue(passwordField.waitForExistence(timeout: 4), "Password field should be visible.")
        clearAndType(password, into: passwordField)

        XCTAssertTrue(tapElement(submitButton), "Email auth submit button should be tappable.")
    }

    private func waitForSignedInGroupsSurface() -> Bool {
        for _ in 0..<3 {
            completeOnboardingIfNeeded()
            dismissNotificationPromptIfNeeded()
            if groupSurfaceExists(timeout: 8) {
                return true
            }
            tapGroupsTabIfPossible()
            dismissNotificationPromptIfNeeded()
            if groupSurfaceExists(timeout: 4) {
                return true
            }
            launch(route: "groups")
        }
        return false
    }

    private func completeOnboardingIfNeeded() {
        let skip = app.buttons["Skip"].firstMatch
        if skip.waitForExistence(timeout: 3) {
            _ = tapElement(skip)
            return
        }
        let next = app.buttons["Next"].firstMatch
        for _ in 0..<4 where next.waitForExistence(timeout: 1) {
            _ = tapElement(next)
        }
        let getStarted = app.buttons["Get Started"].firstMatch
        if getStarted.waitForExistence(timeout: 2) {
            _ = tapElement(getStarted)
        }
    }

    private func testCredential(named key: String) -> String? {
        if let value = ProcessInfo.processInfo.environment[key], !value.isEmpty, !value.hasPrefix("$(") {
            return value
        }
        if let value = Bundle(for: Self.self).object(forInfoDictionaryKey: key) as? String,
           !value.isEmpty,
           !value.hasPrefix("$(") {
            return value
        }
        if let url = Bundle(for: Self.self).url(forResource: "UITestCredentials", withExtension: "plist"),
           let credentials = NSDictionary(contentsOf: url),
           let value = credentials[key] as? String,
           !value.isEmpty {
            return value
        }
        return nil
    }

    /// Dismiss the notification permission sheet, which is raised **asynchronously**.
    ///
    /// `MainTabView` shows it from a `.task` that first awaits sign-in, the initial load and
    /// `authorizationStatus()`. A single 2-second wait raced that: on a freshly erased simulator —
    /// which `RELEASE_VERIFICATION.md` **requires** before a release UI run — the sheet arrived
    /// after the wait expired and then covered the tab bar for the rest of the test.
    ///
    /// That is how `testAddFriendStopsScrollingAtItsContentHeight` failed on 2026-08-25 with
    /// "Could not find hittable tab Friends" while the app was signed in and on Groups. It passed
    /// on a *dirty* simulator, where `hasPromptedNotification` was already set from an earlier run
    /// — so the suite was green precisely when it had skipped the state it needed to handle.
    ///
    /// Polls instead of waiting once, and is safe to call when no sheet appears.
    ///
    /// ⚠️ This did **not** fix `testAddFriendStopsScrollingAtItsContentHeight` on an erased
    /// simulator — at the moment that test fails, "Not Now" does not exist, so no sheet is
    /// covering anything. The sheet hypothesis came from counting occurrences of "Not Now" in the
    /// run log, which count the test *searching* for the button, not the button existing. The real
    /// cause is still unidentified; the leading candidate is `waitForSignedInGroupsSurface`
    /// falling back to `launch(route: "groups")`, which renders `GroupListView` directly with no
    /// tab bar — signed in, Groups visible, no Friends tab, exactly as observed. Not confirmed.
    @discardableResult
    private func dismissNotificationPromptIfNeeded(timeout: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let notNow = app.buttons["Not Now"].firstMatch
            if notNow.exists && notNow.isHittable {
                _ = tapElement(notNow)
                return true
            }
            usleep(300_000)
        }
        return false
    }

    private func dismissSheetIfPossible() {
        if app.buttons["Cancel"].firstMatch.waitForExistence(timeout: 2) {
            app.buttons["Cancel"].firstMatch.tap()
        } else {
            tapVisibleBackButton()
        }
    }

    private func tapCancelIfPossible() {
        let cancelButton = app.buttons["Cancel"].firstMatch
        if cancelButton.waitForExistence(timeout: 2) {
            cancelButton.tap()
            return
        }

        let cancelElement = app.descendants(matching: .any)["Cancel"].firstMatch
        if cancelElement.waitForExistence(timeout: 1) {
            cancelElement.tap()
            return
        }

        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).tap()
    }

    private func dismissKeyboardIfNeeded() {
        guard app.keyboards.firstMatch.exists else { return }

        let appDoneButton = app.buttons["xBill.keyboard.doneButton"].firstMatch
        if appDoneButton.exists {
            appDoneButton.tap()
            return
        }

        let returnKey = app.keyboards.buttons["Return"].firstMatch
        if returnKey.exists {
            returnKey.tap()
            return
        }

        let doneKey = app.keyboards.buttons["Done"].firstMatch
        if doneKey.exists {
            doneKey.tap()
            return
        }

        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)).tap()
    }

    /// Focuses an element and types, asserting the keyboard actually appeared first.
    ///
    /// `element.tap()` followed by `typeText` is the pattern behind two flakes and one 67-minute
    /// hang: XCUITest raises "Neither element nor any descendant has keyboard focus" — or simply
    /// wedges — when the tap did not focus the field. `focusTextInput` retries and confirms the
    /// keyboard, so failures surface as an assertion rather than a stuck run.
    private func typeInto(_ element: XCUIElement, _ text: String) {
        XCTAssertTrue(focusTextInput(element), "Field should accept keyboard focus before typing.")
        element.typeText(text)
    }

    private func clearAndType(_ text: String, into element: XCUIElement) {
        XCTAssertTrue(focusTextInput(element), "Field should accept keyboard focus before clearing.")
        // Park the caret at the END before deleting. A centre tap on a trailing-aligned field
        // lands left of the text, and backspace at position 0 deletes nothing. Even a trailing
        // tap does not always land past the text (2026-11-28: "15.0010"), so verify the field
        // is empty and retry, rather than trusting one tap.
        let placeholder = element.placeholderValue
        // Preferred: long-press → Select All, then the typed text replaces the selection. On a
        // trailing-aligned decimal field no tap position puts the caret after the text (video
        // frame, 2026-11-28: caret before "10"), and the decimal pad has no arrow keys.
        let initial = (element.value as? String) ?? ""
        if !initial.isEmpty && initial != placeholder {
            element.press(forDuration: 1.0)
            let selectAll = app.menuItems["Select All"].firstMatch
            if selectAll.waitForExistence(timeout: 2) {
                selectAll.tap()
                element.typeText(XCUIKeyboardKey.delete.rawValue)
            }
        }
        for _ in 0..<4 {
            let current = (element.value as? String) ?? ""
            if current.isEmpty || current == placeholder { break }
            element.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap()
            element.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 40))
        }
        element.typeText(text)
    }

    private func focusTextInput(_ element: XCUIElement, timeout: TimeInterval = 3) -> Bool {
        guard element.waitForExistence(timeout: timeout) else { return false }

        for _ in 0..<3 {
            if element.isHittable {
                element.tap()
            } else {
                element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }

            if app.keyboards.firstMatch.waitForExistence(timeout: 1) {
                return true
            }

            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }

        return app.keyboards.firstMatch.exists
    }

    // MARK: - Groups

    private func openCreateGroupForm() throws {
        dismissNotificationPromptIfNeeded()

        if app.staticTexts["xBill.pageHeader.title.New Group"].waitForExistence(timeout: 1) {
            return
        }

        for candidate in [
            app.buttons["xBill.groups.createButton"],
            app.buttons["Create Group"].firstMatch
        ] where candidate.waitForExistence(timeout: 2) {
            if tapElement(candidate) {
                if app.staticTexts["xBill.pageHeader.title.New Group"].waitForExistence(timeout: 3) {
                    return
                }
            }
        }

        app.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.095)).tap()
        XCTAssertTrue(app.staticTexts["xBill.pageHeader.title.New Group"].waitForExistence(timeout: 6), "New Group form should open.")
    }

    private func createGroup(named groupName: String) throws {
        try requireGroupsSurface()
        try openCreateGroupForm()
        let nameField = app.textFields["e.g. Weekend Trip"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 3), "New group name field should be visible.")
        XCTAssertTrue(focusTextInput(nameField), "New group name field should accept keyboard focus.")
        nameField.typeText(groupName)
        app.buttons["xBill.createGroup.submitButton"].tap()

        XCTAssertTrue(activeGroupButton(named: groupName).waitForExistence(timeout: 8), "Created group should appear in Groups list.")
    }

    private func openGroup(named groupName: String) throws {
        let group = activeGroupButton(named: groupName)
        XCTAssertTrue(group.waitForExistence(timeout: 8), "Group row should be visible before opening detail.")
        group.tap()
        XCTAssertTrue(app.staticTexts["xBill.pageHeader.title.\(groupName)"].waitForExistence(timeout: 8)
                      || app.buttons["Group actions"].waitForExistence(timeout: 4),
                      "Group detail should open.")
        XCTAssertTrue(app.buttons["Group actions"].waitForExistence(timeout: 4), "Group detail actions should be available.")
    }

    private func archiveCurrentGroup() throws {
        let actions = app.buttons["Group actions"]
        XCTAssertTrue(actions.waitForExistence(timeout: 4), "Group actions should be available before archive.")
        XCTAssertTrue(tapElement(actions), "Group actions should be tappable before archive.")
        XCTAssertTrue(app.buttons["Archive Group"].waitForExistence(timeout: 4), "Archive action should be available.")
        XCTAssertTrue(tapElement(app.buttons["Archive Group"]), "Archive action should be tappable.")
        XCTAssertTrue(app.buttons["Archive Group"].waitForExistence(timeout: 4), "Archive confirmation should appear.")
        XCTAssertTrue(tapElement(app.buttons["Archive Group"]), "Archive confirmation should be tappable.")
        returnToGroupsSurfaceIfNeeded()
    }

    private func activeGroupButton(named name: String) -> XCUIElement {
        activeGroupButtons.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
    }

    private func archivedGroupButton(named name: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", name, " group, archived")).firstMatch
    }

    private func archivedRowButton() -> XCUIElement {
        let identifierMatch = app.buttons["xBill.groups.archivedSectionButton"]
        if identifierMatch.exists { return identifierMatch }
        return app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Archived")).firstMatch
    }

    private func openArchivedGroup(named name: String) {
        let group = archivedGroupButton(named: name)
        for _ in 0..<3 {
            scrollToElement(group, maxSwipes: 2)
            if group.exists {
                group.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                if app.buttons["Group actions"].waitForExistence(timeout: 3)
                    || app.staticTexts["xBill.pageHeader.title.\(name)"].waitForExistence(timeout: 1) {
                    return
                }
            }
        }
    }

    // MARK: - Ledger write helpers



    /// Returns the `List` cell that visually contains `element`.
    ///
    /// SwiftUI exposes these rows as cells with **no identifier and no label**, so no query can
    /// find them by name — which is why twelve attempts to open `.swipeActions` failed: they all
    /// targeted the inner `StaticText`, and a gesture there never reaches the cell that owns the
    /// swipe. Matching by frame is the only handle available. Verified by dumping the hierarchy:
    /// 5 unnamed hittable cells for 3 suggestion rows + 2 payment rows.
    private func cellContaining(_ element: XCUIElement) -> XCUIElement? {
        guard element.exists else { return nil }
        let point = CGPoint(x: element.frame.midX, y: element.frame.midY)
        for i in 0..<app.cells.count {
            let cell = app.cells.element(boundBy: i)
            guard cell.exists else { continue }
            if cell.frame.contains(point) { return cell }
        }
        return nil
    }

    /// Scrolls until the element is actually hittable.
    ///
    /// `waitForExistence` is true for elements that exist in the hierarchy but are **off-screen**,
    /// and a swipe gesture on an off-screen element silently does nothing — which is why the
    /// payment-row cleanup appeared to run and changed nothing. Recent Payments sits below the
    /// suggestion rows, so it is off-screen on first render.
    @discardableResult
    private func scrollUntilHittable(_ element: XCUIElement, maxSwipes: Int = 8) -> Bool {
        // Does NOT require the element to exist first. `List` recycles rows, so one below the
        // fold is absent from the accessibility tree entirely — not merely off-screen. An
        // earlier version guarded on `waitForExistence` and so never scrolled to anything that
        // had not already been rendered, which read as "the row isn't there".
        if element.exists, element.isHittable { return true }
        _ = element.waitForExistence(timeout: 2)
        for _ in 0..<maxSwipes {
            if element.exists, element.isHittable { return true }
            app.swipeUp()
        }
        return element.exists && element.isHittable
    }

    private func paymentHistoryRow(containing text: String) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                                  "xBill.paymentHistory.row.", text))
            .firstMatch
    }

    /// Polls an element's `label`, which — unlike existence — is not covered by
    /// `waitForExistence`. The row object stays the same while its amount changes, so waiting for
    /// existence would return instantly and assert the *old* figure.
    private func waitForLabel(_ element: XCUIElement, toContain text: String, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if element.exists, element.label.contains(text) { return true }
            _ = element.waitForExistence(timeout: 0.3)
        }
        return false
    }


    private func searchGroups(_ text: String) {
        for _ in 0..<3 {
            let searchField = groupsSearchField()
            if searchField.waitForExistence(timeout: 2) {
                // `focusTextInput` rather than a bare `tap()`: it confirms the keyboard actually
                // appeared and retries if not. Typing into an unfocused field raises "Neither
                // element nor any descendant has keyboard focus", which fails the whole test as
                // a runtime error rather than an assertion — a flake this suite hit twice.
                guard focusTextInput(searchField) else {
                    app.swipeDown()
                    continue
                }
                if let value = searchField.value as? String, !value.isEmpty, value != "Search groups" {
                    let fieldClearButton = searchField.buttons["Clear text"]
                    if fieldClearButton.exists {
                        fieldClearButton.tap()
                    }
                    let clearSearchButton = app.buttons["Clear search"]
                    if clearSearchButton.exists {
                        clearSearchButton.tap()
                    }
                }
                searchField.typeText(text)
                dismissKeyboardIfNeeded()
                return
            }
            app.swipeDown()
        }
    }

    private func waitForActiveGroupInGroups(named name: String, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            launch(route: "groups")
            dismissNotificationPromptIfNeeded()
            if groupSurfaceExists(timeout: 4) {
                searchGroups(name)
                let activeGroup = activeGroupButton(named: name)
                scrollToElement(activeGroup, maxSwipes: 3)
                if activeGroup.waitForExistence(timeout: 2) {
                    return true
                }
            }
            RunLoop.current.run(until: Date().addingTimeInterval(1))
        }
        return false
    }

    private func groupsSearchField() -> XCUIElement {
        let identifierMatch = app.textFields["xBill.groups.searchField"]
        if identifierMatch.exists { return identifierMatch }
        return app.textFields["Search groups"].firstMatch
    }

    private var activeGroupButtons: XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", " group, active"))
    }

    private func requireGroupsSurface() throws {
        dismissNotificationPromptIfNeeded()
        if groupSurfaceExists(timeout: 4) { return }
        tapGroupsTabIfPossible()
        dismissNotificationPromptIfNeeded()
        guard groupSurfaceExists(timeout: 6) else {
            XCTFail("Groups surface is not available for regression run.")
            throw RegressionFailure()
        }
    }

    private func groupSurfaceExists(timeout: TimeInterval) -> Bool {
        app.staticTexts["xBill.pageHeader.title.Groups"].waitForExistence(timeout: timeout)
            // Any element type: the header renders as StaticText/Button, never Other, so the old
            // `otherElements` query could not match. Existence, not hittability: on a populated
            // account Home's first group row sits below the tab bar (2026-12-03, SPEND-01 card).
            || app.descendants(matching: .any)["xBill.home.groupsHeader"].firstMatch.waitForExistence(timeout: 0.5)
            || elementIsUsable(app.buttons["xBill.groups.createButton"], timeout: 0.5)
            || elementIsUsable(groupsSearchField(), timeout: 0.5)
            || elementIsUsable(activeGroupButtons.firstMatch, timeout: 0.5)
    }

    private func elementIsUsable(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        guard element.waitForExistence(timeout: timeout) else { return false }
        return element.isHittable || app.frame.contains(element.frame.center)
    }

    private func tapGroupsTabIfPossible() {
        for candidate in [
            app.buttons["xBill.tab.groups"],
            app.otherElements["xBill.tab.groups"],
            app.staticTexts["xBill.tab.groups"],
            app.tabBars.buttons["Groups"],
            app.buttons["Groups"].firstMatch,
            app.otherElements["Groups"].firstMatch
        ] where candidate.waitForExistence(timeout: 0.5) {
            if candidate.isHittable {
                candidate.tap()
                return
            }
        }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.34, dy: 0.93)).tap()
    }

    private func tapTab(identifier: String, label: String) {
        for candidate in [
            app.buttons[identifier],
            app.otherElements[identifier],
            app.staticTexts[identifier],
            app.tabBars.buttons[label],
            app.buttons[label].firstMatch,
            app.otherElements[label].firstMatch
        ] where candidate.waitForExistence(timeout: 1) {
            if candidate.isHittable {
                candidate.tap()
                return
            }
        }
        // Nothing hittable. The commonest cause is a modal covering the tab bar — the
        // notification permission sheet on a freshly erased simulator. Clear it and retry once
        // before failing, so a real navigation defect is not reported as a missing tab.
        if dismissNotificationPromptIfNeeded(timeout: 3) {
            for candidate in [
                app.buttons[identifier],
                app.otherElements[identifier],
                app.staticTexts[identifier],
                app.tabBars.buttons[label],
                app.buttons[label].firstMatch,
                app.otherElements[label].firstMatch
            ] where candidate.waitForExistence(timeout: 1) {
                if candidate.isHittable {
                    candidate.tap()
                    return
                }
            }
        }

        // Say what was on screen instead. This failure alternates with the one in
        // `testAddFriendStopsScrollingAtItsContentHeight` between runs, so it is non-deterministic
        // and both variants mean "the app is not in the tab shell". Guessing from run logs
        // produced four wrong causes; the dump is what will name it.
        let describe: (XCUIElement) -> String = {
            $0.identifier.isEmpty ? "<\($0.label)>" : $0.identifier
        }
        let onScreen = app.staticTexts.allElementsBoundByIndex.prefix(20).map(describe)
            + app.buttons.allElementsBoundByIndex.prefix(20).map(describe)
        XCTFail("Could not find hittable tab \(label). tabBars=\(app.tabBars.count) "
                + "sheets=\(app.sheets.count) onScreen=[\(onScreen.joined(separator: ", "))]")
    }

    private func tapVisibleBackButton() {
        dismissKeyboardIfNeeded()

        let backButtons = app.buttons.matching(NSPredicate(format: "label == %@", "Back"))
        let appFrame = app.frame
        for index in 0..<backButtons.count {
            let button = backButtons.element(boundBy: index)
            if button.exists && button.isHittable {
                button.tap()
                return
            }
            if button.exists && appFrame.contains(button.frame.center) {
                button.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                return
            }
        }

        app.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.08)).tap()
    }

    @discardableResult
    private func tapElement(_ element: XCUIElement) -> Bool {
        guard element.waitForExistence(timeout: 2) else { return false }
        if element.isHittable {
            element.tap()
            return true
        }
        if app.frame.contains(element.frame.center) {
            element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            return true
        }
        return false
    }

    private func returnToGroupsSurfaceIfNeeded() {
        if groupSurfaceExists(timeout: 2) { return }

        for _ in 0..<3 {
            tapVisibleBackButton()
            if groupSurfaceExists(timeout: 3) { return }
        }

        tapGroupsTabIfPossible()
        if !groupSurfaceExists(timeout: 4) {
            launch(route: "groups")
        }
    }

    private func scrollToElement(_ element: XCUIElement, maxSwipes: Int = 8) {
        for _ in 0..<maxSwipes {
            if element.exists && element.isHittable { return }
            app.swipeUp()
        }
    }

    // MARK: - Expenses

    private func openExpenseDetail(title: String) throws {
        let row = expenseRowButton(title: title)
        XCTAssertTrue(row.waitForExistence(timeout: 8), "Expense row should exist before opening detail.")
        row.tap()
        XCTAssertTrue(app.otherElements["xBill.expenseDetail.screen"].waitForExistence(timeout: 8)
                      || app.staticTexts[title].waitForExistence(timeout: 1),
                      "Expense detail should open.")
    }

    private func addExpense(title: String, amount: String) throws {
        let addExpenseButton = app.buttons["Add Expense"].firstMatch
        XCTAssertTrue(addExpenseButton.waitForExistence(timeout: 4), "Add Expense action should be available.")
        addExpenseButton.tap()

        XCTAssertTrue(app.staticTexts["xBill.pageHeader.title.Add Expense"].waitForExistence(timeout: 6), "Add Expense screen should open.")

        let titleField = app.textFields["xBill.addExpense.titleField"]
        XCTAssertTrue(titleField.waitForExistence(timeout: 4), "Expense title field should be visible.")
        typeInto(titleField, title)

        let amountField = app.textFields["xBill.addExpense.amountField"]
        XCTAssertTrue(amountField.waitForExistence(timeout: 4), "Amount field should be visible.")
        typeInto(amountField, amount)
        dismissKeyboardIfNeeded()

        let saveButton = app.buttons["xBill.addExpense.saveButton"]
        XCTAssertTrue(saveButton.waitForExistence(timeout: 4), "Save Expense button should be visible.")
        XCTAssertTrue(saveButton.isEnabled, "Save Expense button should be enabled after entering required fields.")
        if !saveButton.isHittable {
            dismissKeyboardIfNeeded()
        }
        XCTAssertTrue(saveButton.waitForExistence(timeout: 4), "Save Expense button should remain visible after dismissing keyboard.")
        saveButton.tap()

        XCTAssertTrue(app.staticTexts["xBill.pageHeader.title.Add Expense"].waitForNonExistence(timeout: 12), "Add Expense screen should dismiss after save.")
        XCTAssertTrue(app.buttons["Group actions"].waitForExistence(timeout: 4), "Group detail should be visible after save.")
        XCTAssertTrue(expenseRowButton(title: title).waitForExistence(timeout: 12), "Saved expense row should appear after save.")
    }

    private func openGroupTab(_ title: String) throws {
        let tab = app.buttons[title]
        XCTAssertTrue(tab.waitForExistence(timeout: 4), "\(title) tab should exist.")
        tab.tap()
    }

    private func openAddExpenseForm() throws {
        let addExpenseButton = app.buttons["Add Expense"].firstMatch
        XCTAssertTrue(addExpenseButton.waitForExistence(timeout: 4), "Add Expense action should be available.")
        addExpenseButton.tap()
        XCTAssertTrue(app.staticTexts["xBill.pageHeader.title.Add Expense"].waitForExistence(timeout: 6), "Add Expense screen should open.")
    }

    private func expenseRowButton(title: String) -> XCUIElement {
        let identifierMatch = app.buttons["xBill.expenseRow.\(title)"]
        if identifierMatch.exists { return identifierMatch }
        let anyIdentifierMatch = app.descendants(matching: .any)["xBill.expenseRow.\(title)"]
        if anyIdentifierMatch.exists { return anyIdentifierMatch }
        return app.buttons.matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
    }

    private func commentFieldElement() -> XCUIElement {
        let identifierMatch = app.textFields["xBill.expenseDetail.commentField"]
        if identifierMatch.exists { return identifierMatch }
        let placeholderMatch = app.textFields["Add a comment…"].firstMatch
        if placeholderMatch.exists { return placeholderMatch }
        return app.descendants(matching: .any)["xBill.expenseDetail.commentField"]
    }

    private func postCommentButton() -> XCUIElement {
        let identifierMatch = app.buttons["xBill.expenseDetail.postCommentButton"]
        if identifierMatch.exists { return identifierMatch }
        return app.buttons["Post comment"].firstMatch
    }

    // MARK: - Test Data

    private func uniqueName(prefix: String) -> String {
        "\(prefix)-\(uniqueSuffix())"
    }

    private func uniqueSuffix() -> String {
        let timestamp = Int(Date().timeIntervalSince1970 * 1000) % 100_000
        return "\(timestamp)-\(Int.random(in: 100...999))"
    }
}

private extension CGRect {
    var center: CGPoint {
        CGPoint(x: midX, y: midY)
    }
}
