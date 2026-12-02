# xBill 1.10 — five features: design

Date: 2026-12-02 · Status: **awaiting owner review** · Target: 1.10 (1.9 ships first, unchanged)

The owner asked for all five on 2026-12-02. The UI refresh is parked until these are done
(memory: `project_xbill_ui_refresh.md`).

Build order, cheapest-risk first, each one shippable on its own:

1. Offline add
2. Remind a friend
3. My spending summary
4. "Hey Siri, add an expense"
5. Share a receipt into xBill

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

## 2. Remind a friend

**Today.** No way to nudge someone who owes you. `NotificationService.scheduleSettlementReminder`
exists, but it is a local alert to *yourself*, and **nothing calls it**. It will be deleted.

**Change.** In a group's **Settle Up**, a row where *someone owes you* gets a **Remind** button next
to Record Payment. Tapping it sends that person a push: "Vijay reminded you: you owe $17.82 in
Kelley's Island Trip". They also get a row in their Activity.

**Server: one new Edge Function, `send-reminder`. No migration.**
- **Authentication:** the same `requireAuth` as every notify function.
- **Who may remind whom:** the function calls `get_group_balances()` **as the caller**, using a
  client built with the caller's JWT, so RLS applies. Inside that group the caller's balance must be
  **> 0** and the recipient's **< 0**. Otherwise it returns 403 and sends nothing.
- **Where the amount comes from:** **the server computes it**: `min(caller balance, −recipient
  balance)`. The client's figure is never used. That way nobody can send a group-mate a reminder
  for an invented amount.
- **Rate limit: one reminder per person, per group, per day**, enforced by the existing
  `notifications.dedupe_key` (`reminder:<group>:<from>:<to>:<UTC date>`, upsert with
  `ignoreDuplicates`). If the row already existed, no push is sent, and the response says
  `alreadyReminded`. The button then reads "Reminded today".
- **⚠️ Compatibility decision: the Activity row uses the existing type `settlementMade`.**
  Every shipped client decodes `event_type` into a closed enum (`NotificationEventType`), and the
  fetch decodes the whole list. **One row with a new type would make Activity fail to load for every
  user on 1.0–1.9.** The database CHECK (migration 040) would also reject it. The title and subtitle
  carry the meaning ("Payment reminder"). It shows with the settlement icon on old clients.
- **Mute:** honours the recipient's existing **Settlements** notification toggle
  (`recipientsAllowing(…, 'settlements')`). It is relabelled "Payments & reminders" in 1.10.
- **Future-proofing in 1.10:** make `NotificationEventType` decode unknown values as `.other`
  instead of throwing. A future release can then add real types once 1.10 is widespread.

**Tests:** unit tests for the button state (shown only when `toUserID == me`; "Reminded today"
after a successful send; hidden for a non-party). The Edge Function is verified live, after
approval, with a probe: caller-is-creditor → sent; caller-is-debtor → 403; second call the same
day → `alreadyReminded`; anon → 401. The probe uses a disposable test group with the UI-test
account and a seeded second user, so no real person is pushed.

**Deploy:** `send-reminder` must be deployed before 1.10 ships. **Needs your approval at the time.**

---

## 3. My spending summary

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

## 4. "Hey Siri, add an expense"

**Today.** One intent: `CheckBalanceIntent`, headless, answered from the widget cache.

**Change.** **`AddExpenseIntent`**: "Add an expense in xBill", with optional **amount**,
**description** and **group** (the existing `GroupEntity`). Siri asks for any that are missing.

- **It opens the app** (`openAppWhenRun = true`) on Add Expense, pre-filled and split equally with
  you as payer. **You tap Save.** It does not save headlessly, because:
  - an intent can run out of process, and xBill's session is in a Keychain item with no shared
    access group. CLAUDE.md's rule: reads may use the cache, but writes must open the app.
  - a misheard "$400" saved without confirmation is a worse outcome than one extra tap.
- **Routing:** a new `AppState.pendingAddExpense` (group id, amount, title), the same pattern as
  `pendingAddFriendUserID`. `MainTabView` consumes it.
- **Shortcut phrases** are added to `XBillShortcuts` alongside the balance ones.

**Tests:** unit tests for the pre-fill mapping (amount string → `Decimal` through the decimal string,
never `Double`; an unknown group → the group picker). **Device-only:** Siri, Shortcuts and Spotlight,
all three. CLAUDE.md records that Siri vocabulary only refreshed after more than a plain reinstall.

---

## 5. Share a receipt into xBill

**Today.** You can scan only from inside Add Expense.

**Change.** A **Share Extension** target, `xBillShare`. From Photos, Mail, Files or a screenshot:
Share → xBill. The extension:
1. accepts **one image** (JPEG/PNG/HEIC; a PDF's first page is out of scope for now)
2. writes it to the App Group container (`group.com.vijaygoyal.xbill/SharedReceipts/<uuid>.jpg`,
   downscaled to 2000 px)
3. shows "Saved to xBill: open xBill to split it" and closes

**The extension does no OCR and no network.** It has no session (the Keychain is not shared) and
a tight memory limit. On next open, xBill finds the pending file, asks **which group**, then opens
the existing receipt review with that image (`ReceiptViewModel.scan(pages:)`). After use, or after
7 days, the file is deleted.

**Why not open the app directly:** Apple does not allow share extensions to launch their host app.
The workarounds use private API and risk App Review rejection. A one-line "open xBill" note is the
supported route. *Owner decision if you'd rather try an action extension instead.*

**Signing:** a new bundle id, `com.vijaygoyal.xbill.share`, with the App Group. Automatic signing can
register it (`-allowProvisioningUpdates`), but only with Xcode **signed in to your Apple account**
(memory: signed-out Xcode breaks distribution but not device installs). The privacy manifest needs
an entry for the extension. **This is the riskiest of the five, so it goes last.**

**Tests:** unit tests for the pending-file store (write, list, expire after 7 days, delete after
use). **Device-only:** share from Photos and from Mail; check the extension's memory with a large
HEIC.

---

## Cross-cutting

- **Release:** all five ship in 1.10. Each is behind nothing (no feature flags). The only server
  change is the `send-reminder` Edge Function (approval needed). **No migrations.**
- **Old clients:** 1.0–1.9 are unaffected. Reminders reach them as a normal settlement-type
  Activity row and push.
- **Privacy manifest / policy:** the outbox stores expense data on the phone, which xBill already
  caches, so no new category. The Share Extension needs its own manifest entry. Reminders send a
  name and amount to a group-mate who can already see both.
- **Done means:** unit tests and mutation per feature; full unit suite and UI regression green; a
  Release build; device checks for Siri, the Share Extension, offline add and Remind (two accounts
  needed for Remind, or the UI-test account plus the seeded member); CLAUDE.md, AUDIT_REPORT.md
  and memory updated per feature.

## Open questions for the owner

1. **Reminder type:** OK to send reminders as a settlement-type row (old clients stay safe), with a
   proper type added in a later release? *(Recommended.)*
2. **Share extension:** OK with "saved, open xBill to finish" (the supported way), not jumping
   straight into the app?
3. **Siri:** OK that Siri pre-fills and **you tap Save**, rather than saving by voice alone?
