# xBill 1.10 — offline add and spending summary: design

Date: 2026-12-02 · Status: **owner-approved scope 2026-12-02** · Target: 1.10 (1.9 ships first, unchanged)

Five features were proposed on 2026-12-02. On review the owner **dropped Remind a friend, Siri
add-expense and Share a receipt** as unnecessary complexity. Do not re-propose them for 1.10.
The UI refresh stays parked until these two are done (memory: `project_xbill_ui_refresh.md`).

**Deviations decided in the plan** (`docs/superpowers/plans/2026-12-02-v110-offline-add-and-spending.md`), built
2026-12-03:

1. Unsent expenses sit in their own **"Waiting to send"** section at the top of the group's list, not merged into
   `GroupViewModel.expenses`, and count toward no balance until the server has them. This keeps them out of edit,
   delete and detail, which would all fail on a row the server doesn't have.
2. My Spending makes **one new request**, `fetchSplits(userID:since:)`, bounded to the 6-month window. This spec said zero, but Home stopped loading
   splits in PERF-02.
3. **No UI test for offline add.** Forcing the app offline in XCUITest would also break group creation in the same
   test. Unit tests cover the logic; a device airplane-mode check covers the real path.

Build order, each shippable on its own:

1. Offline add
2. My spending summary

---

## 1. Offline add

**Today.** `AddExpenseViewModel.save()` calls `createExpense` once. With no signal it throws and
the user sees "Something went wrong". The expense is lost unless they re-type it.

**Change.** If the save fails *because of the network*, or the phone is offline when Save is tapped,
the expense goes into an **outbox** on the phone. The sheet closes as if it had saved. The expense
appears in its group straight away, marked **"Waiting to send"**. The outbox sends it when the phone
is back online.

- **Safe to retry by construction.** Each queued item keeps the `draftID` it was created with and
  re-sends it as `p_id`. Migration 062 (DUP-01, live) returns the existing row on a replay, so a send
  whose reply was lost cannot create a duplicate.
- **When it sends:** on reconnect (`NetworkMonitor`), on app foreground, and at launch, oldest first.
  It sends one item at a time, and **only for the signed-in user who created it**.
- **What counts as "the network":** `URLError` codes for no connection, timeout, lost connection and
  DNS failure. Anything else (RLS refusal, validation, removed from the group) is **not** queued. It
  still shows today's error, so a server "no" never sits silently in an outbox.
- **If a queued item is later refused** (for example, the user was removed from the group while
  offline), it is marked **"Couldn't send"** in the group, with **Retry** and **Discard**. It is never
  dropped silently.
- **Out of scope offline:** foreign-currency expenses. The exchange rate needs the network, so
  offline Save on one keeps today's error, with a clearer message ("Needs a connection to convert
  currency"). Receipt scanning works offline already (on-device OCR) and feeds the same Save.
- **Storage:** a JSON file in Application Support, holding the full `createExpense` arguments. No
  receipt images are held. **Sign-out with items still queued asks first** ("1 expense hasn't been
  sent. Sign out anyway?").
- **After a successful send:** run `notifyExpenseAdded`, as today.

**Files:** new `Services/ExpenseOutbox.swift`; `AddExpenseViewModel.save()` gains the queue branch;
`GroupViewModel` merges outbox items into `expenses` (the same idea as `locallyCreatedExpenses`);
`XBillExpenseRow` gets a pending/failed badge; sign-out confirmation in Profile.

**Tests:** a fake `ExpenseDataProviding` that throws `URLError(.notConnectedToInternet)`. Covered:
the item is queued, appears in the group as pending, flushes on reconnect with the **same** `p_id`,
and an RLS error is *not* queued. Mutation: dropping the stored `draftID` must fail the same-`p_id`
test. A UI test runs in airplane-style mode via a launch argument that forces `isConnected = false`.

---

## 2. My spending summary

**Today.** `GroupStatsView` already shows, per group: total, by category, monthly, paid-by-member.
These are **group** totals. Nothing shows **your own share**, or anything across groups.

**Change.** A **"This month"** card on Home: "You spent $214 this month", with the top category.
Tapping it opens **My Spending**:
- your share per month, last 6 months, as a bar chart
- your share by category, this month and last
- your share by group

**"Your share" means your split amount** on each expense, not what you paid. Settlements are
excluded: they move money, they aren't spending.

**Currencies:** totals are per currency and never converted. With two currencies there are two
figures, side by side, so no rate fetch can make a number wrong.

**Data:** Home already loads every group's expenses (`expensesForAllGroups`) and splits. One pure
function, `SpendingSummary.make(expenses:splits:userID:now:calendar:)`, does all the arithmetic, and
the view only renders it. Zero new requests.

**Tests:** `SpendingSummary` gets table tests covering a month boundary, time zone, mixed
currencies, an expense you're not in, and a settlement ignored. Mutation: summing the paid amount
instead of the split must fail.

---

## Cross-cutting

- **Release:** both ship in 1.10, no feature flags. **No server changes at all**: no migrations,
  no Edge Functions.
- **Old clients:** 1.0–1.9 are unaffected; both features are client-only.
- **Privacy manifest / policy:** the outbox stores expense data on the phone, which xBill already
  caches, so no new category.
- **Done means:** unit tests and mutation per feature; full unit suite and UI regression green; a
  Release build; device checks for offline add (airplane mode) and the spending card; CLAUDE.md,
  AUDIT_REPORT.md and memory updated per feature.
