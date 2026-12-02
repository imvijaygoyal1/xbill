# xBill Release Verification

Use this runbook before App Store submission or after backend changes. It is intentionally manual-friendly: each section states what to check and what result is expected.

## 1. Backend Verification

Run from `/Users/vijaygoyal/MyiOSApp/xBill`.

### Supabase Project Reachability

```bash
curl -I --max-time 15 https://rhdhazevigbchmwzesok.supabase.co
dig +short rhdhazevigbchmwzesok.supabase.co
```

Expected:

- Host resolves.
- Supabase responds. A root `HTTP 404` is acceptable because the project root is not an app route.

### Local App Credentials

Check that `Secrets.xcconfig` exists and points to the production Supabase project. Do not print the anon key.

Expected:

- `SUPABASE_URL` resolves to `https://rhdhazevigbchmwzesok.supabase.co`.
- `SUPABASE_ANON_KEY` is present.

### Keep-Alive

```bash
# GitHub Actions should run every 3 days:
curl -s 'https://api.github.com/repos/imvijaygoyal1/xbill/actions/runs?per_page=5'
```

Expected:

- Recent `Supabase Keep-Alive` runs are `completed` / `success`.
- Manual Supabase keep-alive PATCH/read-back updates `public.keep_alive.updated_at`.

### Migrations

```bash
supabase migration list --linked
```

Expected:

- Local and remote migration numbers match.
- Current expected latest migration: **`063`** (`friends_activity_realtime`, deployed
  2026-12-02 for v1.9; `062_add_expense_idempotent` the same day). **1.9 clients send `p_id` and
  need 062 live, or adding an expense fails with PGRST202.** Verify local = remote through 063 immediately before release; do not rely on this document as proof
  of live state.

> This line has been stale before — it read `041` from 2026-08-01 until 2026-09-03 while thirteen
> further migrations shipped. **Update it in the same commit as any `supabase db push`.**

### Anon EXECUTE on SECURITY DEFINER functions

```bash
supabase db query --linked <<'SQL'
select p.proname,
       has_function_privilege('anon', p.oid, 'EXECUTE') as anon_can_execute
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public' and p.prosecdef
order by 2 desc, 1;
SQL
```

Expected: every `anon_can_execute = true` is one you can name a reason for. **On 2026-09-03 that
was 13 of 18** — so the expected value is not "none", it is "none you cannot justify". Each must
either be unreachable for a NULL caller (an `auth.uid() IS NULL` RAISE, or a guard that fails
closed), a trigger function, or deliberately public like `get_invite_preview`.

This check exists because the class produced two findings on 2026-08-31 and **neither came from a
test**: `PURGE-02` (an anon-executable bulk-delete whose ownership guard is skipped when
`auth.uid()` is NULL) and `SECDEF-01` (two profile-lookup functions protected only by
`id != NULL` evaluating to never-true — SQL three-valued logic, not intent). Both were found by
querying production by hand. Note that a `REVOKE ... FROM PUBLIC` in a migration **does not**
remove Supabase's explicit grant to `anon`; revoke by name.

### Realtime Publication

```bash
supabase db query --linked <<'SQL'
select schemaname, tablename
from pg_publication_tables
where pubname = 'supabase_realtime'
  and schemaname = 'public'
order by tablename;
SQL
```

Expected rows:

- `comments`
- `group_members`
- `groups`

### Edge Functions

```bash
supabase functions list --project-ref rhdhazevigbchmwzesok
supabase secrets list --project-ref rhdhazevigbchmwzesok
```

Expected active functions:

- `delete-account`
- `invite-member`
- `notify-expense`
- `notify-settlement`
- `notify-comment`
- `notify-friend-request`

Expected secret names:

- `RESEND_API_KEY`
- `INVITE_FROM_EMAIL`
- `APNS_KEY_ID`
- `APNS_PRIVATE_KEY`
- `APNS_TEAM_ID`
- `SUPABASE_URL`
- `SUPABASE_ANON_KEY`
- `SUPABASE_SERVICE_ROLE_KEY`

### Public Web Pages

```bash
for u in \
  https://xbill.vijaygoyal.org \
  https://xbill.vijaygoyal.org/invite \
  https://xbill.vijaygoyal.org/privacy \
  https://xbill.vijaygoyal.org/terms
do
  curl -L -I --max-time 15 "$u"
done
```

Expected:

- Each URL ends at `HTTP 200`.
- Privacy and Terms pages render raw HTML, not escaped/Cocoa HTML output.

### Exchange Rate API

```bash
curl -s --max-time 15 'https://open.er-api.com/v6/latest/USD'
```

Expected:

- JSON response has `"result":"success"`.
- `rates` contains common currencies such as `INR`.

## 2. Reviewer Account Verification

Reviewer account:

- Email: `appreviewer@xbill.vijaygoyal.org`
- Password: stored outside git in Supabase Auth and App Store Connect review notes.

Verify seed data:

```bash
supabase db query --linked <<'SQL'
select
  (select count(*) from auth.users where email = 'appreviewer@xbill.vijaygoyal.org') as auth_users,
  (select count(*) from public.profiles where email = 'appreviewer@xbill.vijaygoyal.org') as profiles,
  (select count(*) from public.groups where name = 'Tokyo Trip') as tokyo_groups,
  (select count(*) from public.group_members where group_id = 'cccccccc-cccc-cccc-cccc-cccccccccccc') as tokyo_members,
  (select count(*) from public.expenses where group_id = 'cccccccc-cccc-cccc-cccc-cccccccccccc') as tokyo_expenses,
  (select count(*) from public.splits where expense_id in (select id from public.expenses where group_id = 'cccccccc-cccc-cccc-cccc-cccccccccccc')) as tokyo_splits,
  (select count(*) from public.comments where expense_id in (select id from public.expenses where group_id = 'cccccccc-cccc-cccc-cccc-cccccccccccc')) as tokyo_comments,
  (select count(*) from public.ious) as ious_total;
SQL
```

**Payment handles must be `NULL` on every seeded profile.** Run this and expect `0`:

```bash
supabase db query --linked <<'SQL'
select count(*) from public.profiles
 where venmo_handle is not null or paypal_handle is not null;
SQL
```

A fabricated or personal handle on a demo profile becomes a **live deep link**: a reviewer taps
PayPal in Settle Up and lands on the provider's error page, which reads as an xBill defect — or
worse, on a real person's payment page. This has now happened twice: seeded handles in July
(`'appreviewer'`), and a hand-typed `paypal_handle` found by this runbook on 2026-08-03 and
cleared. The seed writes `NULL` correctly, so any non-zero count came from a human entering one
during testing. Check it before every submission.

Expected:

- `auth_users = 1`
- `profiles = 1`
- `tokyo_groups = 1`
- `tokyo_members = 3`
- `tokyo_expenses = 5`
- `tokyo_splits = 15`
- `tokyo_comments >= 2` (was 4 on 2026-08-03 — extra comments from device testing are harmless to a reviewer; the count only needs to be non-empty)
- `ious_total >= 1`

## 3. Simulator Smoke Test

Use a fresh install when possible.

### Launch

- Build Debug or Release.
- Install on simulator.
- Launch app.

Expected:

- App opens without crash.
- Auth screen appears for fresh install.
- Privacy and Terms links open correctly.

### Sign In

- Sign in with `appreviewer@xbill.vijaygoyal.org` and the rotated reviewer password.

Expected:

- Sign-in succeeds.
- Home loads without backend errors.
- `Tokyo Trip` appears.

### Core Tabs

Check:

- Home
- Groups
- Friends
- Activity
- Profile

Expected:

- Each tab loads.
- No blocking error alerts.
- Profile shows reviewer display name and legal/settings entries.

### Group Flow

Open `Tokyo Trip`.

Expected:

- 3 members visible.
- 5 expenses visible.
- Existing comments visible.
- Balances are non-zero and reasonable for seeded data.

### Expense Flow

Create a small test expense in a disposable group or clearly named test group.

Expected:

- Expense saves.
- Splits are created.
- Group balance updates.
- Activity updates.

### Comment Flow

Add a comment to an expense.

Expected:

- Comment appears immediately.
- Reopening the expense still shows the comment.

### Receipt Flow

Check both paths:

- Manual receipt entry.
- OCR scan path if simulator/device image flow is practical.

Expected:

- Manual entry reaches review/add-expense flow.
- OCR-only behavior remains true: receipt image is not uploaded or attached.

## 4. Automated UI Regression Suite

The primary end-to-end UI regression target is `xBillUITests/RegressionUITests.swift`. It uses the local ignored `xBillUITests/UITestCredentials.plist` or the `XBILL_TEST_EMAIL` / `XBILL_TEST_PASSWORD` environment variables for email sign-in.

Run from `/Users/vijaygoyal/MyiOSApp/xBill`:

```bash
scripts/seed-ui-test-data.sh --execute
```

```bash
scripts/run-coverage.sh full
```

For a faster UI-only pass:

```bash
scripts/run-coverage.sh regression-ui
```

> ⚠️ **`regression-ui` runs `RegressionUITests` only.** `OnboardingUITests` — which covers the
> signed-out auth screen and asserts its Terms/Privacy links are `isHittable` — is **not** in that
> mode, so a change to auth or to a shared button component can regress it invisibly. Before a
> submission use `scripts/run-coverage.sh full`, or run it explicitly:
>
> ```bash
> xcodebuild test -project xBill.xcodeproj -scheme xBill \
>   -destination 'id=DA97985A-F7CC-44F6-8281-9DD24C22B978' \
>   -only-testing:xBillUITests/OnboardingUITests
> ```

Current `RegressionUITests` coverage:

- `testAuthValidationRegression` — verifies signed-out email-auth validation, forgot-password sheet, create-account mode, and password mismatch messaging.
- `testMainTabsLoadRegression` — verifies Home, Groups, Friends, Recent Activity, and Profile through real tab navigation.
- `testCreateGroupValidationRegression` — verifies New Group form disabled/enabled state and Back navigation.
- `testExpenseFormValidationRegression` — verifies Add Expense required-field behavior and Back navigation.
- `testSplitModeControlsRegression` — verifies Equal, Exact, By %, and Shares split-mode controls on Add Expense.
- `testCoreGroupExpenseArchiveRegression` — creates a group, adds an expense, verifies the expense row and group balance tabs, then archives the group.
- `testExpenseDetailCommentsRegression` — creates a group and expense, posts a comment in expense detail, and verifies the comment persists after reopening the expense.
- `testArchiveUnarchiveRegression` — creates and archives a group, finds it in the archived section, unarchives it, verifies it returns to the active list, then archives cleanup data.
- `testReceiptManualReviewRegression` — verifies receipt scan entry, manual review, merchant/total fields, add-item controls, and cancel path.
- `testGroupSettingsInviteAndCurrencyLockRegression` — verifies Manage Group, invite email/link routes, and post-expense currency lock messaging.
- `testSettleUpAndActivitySurfacesRegression` — verifies Settle Up empty-state behavior and Activity filter surfaces.
- `testFriendsAddSearchRegression` — verifies Friends tab, Add Friend sheet, no-results search state, and Import Contacts action.
- `testProfileEditAndPaymentHandleValidationRegression` — verifies Profile tab, Edit Profile sheet, Venmo validation, and Sign Out row reachability.
- `testProfileQRCodeAndAccountCancelRegression` — verifies QR-code route, delete-account confirmation cancel, and sign-out confirmation cancel.

Expected skips:

- None when credentials are present. Missing `XBILL_TEST_EMAIL` / `XBILL_TEST_PASSWORD` or local ignored `xBillUITests/UITestCredentials.plist` should fail auth bootstrap instead of producing misleading skipped regression coverage.

Most recent verified result:

- Date: 2026-07-15
- Result bundle: `TestResults/Coverage/2026.07.15_22-03-05-full.xcresult`
- Coverage reports: `TestResults/Coverage/2026.07.15_22-03-05-full-report.txt` and `TestResults/Coverage/2026.07.15_22-03-05-full-report.json`
- Structured result: `168` total tests, `168` passed, `0` failed, `0` skipped.
- Top-level coverage: `xBill.app 60.33% (17335/28734)`, `xBillTests.xctest 99.25% (1727/1740)`, `xBillUITests.xctest 77.83% (1552/1994)`, `xBillWidgetCore.framework 26.99% (61/226)`, `xBillWidgetTests.xctest 100.00% (104/104)`, `xBillWidget.appex 0.00% (0/3)`.

Notes:

- Run `scripts/seed-ui-test-data.sh --execute` before full regression. It creates or repairs stable prerequisite groups for the UI test account so seed-dependent archive/menu tests do not skip after cleanup.
- The suite creates uniquely named disposable groups and archives cleanup groups so the active list is not polluted.
- The suite uses clean signed-out relaunches before credential entry when a test needs authentication and the app is not already signed in.
- Stable UI identifiers exist for auth fields/actions, Add Expense fields/actions, split controls, receipt scan/review, group settings/invites, expense-detail comments, profile edit/payment/QR/delete/sign-out rows, Add Friend search/import contacts, and `XBillSearchBar` identifier injection.
- The suite does not cover push notification delivery, offline behavior, multi-user realtime sync, payment-provider handoff, App Store review metadata, or visual screenshot diffing. Keep those as separate manual or targeted checks.

## 5. UI Test Data Seed

Some GroupFlow UI tests intentionally verify behavior on an existing active or archived group. Seed those prerequisites before full regression:

```bash
scripts/seed-ui-test-data.sh --execute
```

Expected:

- `SeedActive-Regression` exists, belongs to the UI test account, and is active.
- `SeedArchived-Regression` exists, belongs to the UI test account, and is archived.
- The UI test account has active membership in both seed groups.
- Rerunning the script is idempotent: existing seed groups are repaired, not duplicated.
- Seed groups are not targeted by the disposable cleanup script.

Preview seed state without writing:

```bash
scripts/seed-ui-test-data.sh
```

## 6. UI Test Data Cleanup

UI regression tests create disposable groups with approved prefixes such as `Regression-`, `ExpenseForm-`, `ArchiveCycle-`, `ExpenseDetail-`, `ReceiptManual-`, `SplitModes-`, `GroupSettings-`, `SettleSurface-`, `UITest-`, and `ArchiveTest-`.

`scripts/run-coverage.sh full` and `scripts/run-coverage.sh regression-ui` automatically run cleanup at exit, then verify the cleanup dry-run returns no remaining disposable groups.

Preview cleanup for the UI test account:

```bash
scripts/purge-ui-test-groups.sh
```

Execute cleanup:

```bash
scripts/purge-ui-test-groups.sh --execute
```

Expected:

- Dry-run lists only groups owned by the UI test account and matching approved test prefixes.
- `--execute` permanently deletes those groups.
- UI coverage modes fail the command if post-run cleanup cannot verify an empty dry-run result.
- Existing foreign keys cascade cleanup to `group_members`, `group_invites`, `expenses`, `splits`, and `comments`.
- Real user groups are not targeted because both owner and prefix checks are required.
- Seed groups are preserved because their exact names use the `SeedActive-` and `SeedArchived-` prefixes, which are not in the purge allowlist.

## 7. Realtime Verification

The backend publication must include `groups`, `group_members`, and `comments`.

Recommended manual test:

1. Launch app and sign in.
2. Open Home or Groups.
3. From another client/session, make a group update or membership change.
4. Wait without pull-to-refresh.

Expected:

- App refreshes affected group/member state automatically.

For comments:

1. Open an expense detail.
2. Add a comment from another session/device.

Expected:

- Comment appears via realtime.

## 8. Account Deletion Verification

Do not use the reviewer account for destructive deletion tests.

Use a disposable account.

Expected:

- Delete Account action is available in Profile.
- App explains that profile/avatar/payment handles/device tokens are removed.
- Shared expense records remain for other group members.
- Deletion succeeds.
- User is signed out.
- Deleted user cannot sign back in with the same credentials unless recreated.

Backend expectations:

- Auth user removed.
- `profiles` row removed.
- Device tokens removed.
- Avatar object removed if present.
- Historical shared expense/member snapshots remain readable where product policy requires it.

## 9. App Store Readiness

### Bundle Shape — check the BUILT plist, not `project.yml`

Apple reads the compiled `Info.plist`, and build settings do not always survive to it. Verify
against a real Release build:

```bash
xcodebuild build -project xBill.xcodeproj -scheme xBill -configuration Release \
  -destination 'generic/platform=iOS'
P=$(ls -d ~/Library/Developer/Xcode/DerivedData/xBill-*/Build/Products/Release-iphoneos/xBill.app | head -1)/Info.plist
plutil -extract UIDeviceFamily xml1 -o - "$P" | grep integer      # expect ONLY <integer>1</integer>
plutil -p "$P" | grep -A2 'UISupportedInterfaceOrientations"'      # expect Portrait
plutil -extract ITSAppUsesNonExemptEncryption raw "$P"             # expect false
```

Expected:

- `UIDeviceFamily` is **`[1]`** — iPhone only. If it contains `2`, the bundle claims iPad support
  and App Store Connect applies **iPad multitasking** rules.
- `UISupportedInterfaceOrientations` (the **generic** key) is present. A `~iphone`-only variant does
  not satisfy the validator.

**This rejected an upload on 2026-08-04** (error 90474). `project.yml` set
`TARGETED_DEVICE_FAMILY: "1"` in `settings.base`, but **xcodegen writes its own per-target default
of `"1,2"` for an iOS application**, overriding it — so the app shipped as universal while the
widget targets, which set it explicitly, were correct. The error text blamed missing orientations;
adding all four would have "fixed" the upload while shipping iPad support the UI was never built or
tested for. Fixed by pinning `TARGETED_DEVICE_FAMILY: "1"` on the app target itself.

Nothing in the test suites catches this: every device run used a physical iPhone and every simulator
run an iPhone model, so the iPad claim is only observable at App Store validation.

### ⚠️ `aps-environment` — check the EXPORTED build, never the archive

A plain `xcodebuild archive` signs with the **development** provisioning profile, which
**overrides** the `production` value in `xBill/xBill.entitlements`. So the archive reports:

```
aps-environment => development        ← expected, and NOT a defect
```

Reading that off the archive is misleading in both directions: it looks broken when it is fine,
and it cannot tell you whether the shipped build is correct. Only the App Store export re-signs
with the distribution profile. Check there:

```bash
xcodebuild -exportArchive -archivePath X.xcarchive -exportPath out \
  -exportOptionsPlist export.plist -allowProvisioningUpdates
unzip -q out/xBill.ipa -d ipa
codesign -d --entitlements - --xml ipa/Payload/xBill.app | plutil -p - | grep aps-environment
```

**Expected: `production`.** This matters more than it looks: a build shipped with `development`
gives every App Store user a **sandbox** token, and the notify functions would post it to the
production host and get `BadDeviceToken` — silently, for everyone. That is `PUSH-02`/`PUSH-04`
exactly, and it is worth one command to rule out per release. Verified `production` for 1.5 (7).

### dSYMs — archive and check the UUIDs match

```bash
xcodebuild archive -project xBill.xcodeproj -scheme xBill -configuration Release \
  -destination 'generic/platform=iOS' -archivePath /tmp/xBill.xcarchive -allowProvisioningUpdates
ls /tmp/xBill.xcarchive/dSYMs                    # expect app, widget appex and widget core
dwarfdump --uuid /tmp/xBill.xcarchive/Products/Applications/xBill.app/xBill
dwarfdump --uuid /tmp/xBill.xcarchive/dSYMs/xBill.app.dSYM
```

Expected: three dSYMs, and the binary's UUID **identical** to its dSYM's.

**Rejected an upload on 2026-08-04.** `DEBUG_INFORMATION_FORMAT: dwarf-with-dsym` and
`GCC_GENERATE_DEBUGGING_SYMBOLS: NO` were both set on Release and contradict each other — with no
symbols generated there is nothing to put in the dSYM. The `NO` came from security finding **L4**
and bought nothing: `STRIP_INSTALLED_PRODUCT = YES` already strips symbols from the shipped binary,
and a `.dSYM` is a separate artefact never delivered to users. The real cost was unsymbolicated
crash reports — every production crash would have arrived as raw addresses.

### App Icon — no alpha channel

```bash
for f in xBill/Assets.xcassets/AppIcon.appiconset/*.png; do
  sips -g hasAlpha "$f" | grep -q "hasAlpha: yes" && echo "ALPHA: $(basename $f)"
done
```

Expected: **no output.** Any alpha fails the upload with error 90717 ("large app icon … can't be
transparent or contain an alpha channel").

**Rejected an upload on 2026-08-04.** All 13 icons carried alpha, with fully transparent corners —
a ~67px radius baked into a 1024px icon. Note the trap: iOS applies its **own** corner mask
(~22% radius, far more aggressive than the 6.5% baked in), so those corners were never visible and
the transparency served no purpose. Fixed by compositing each icon onto its own background colour,
sampled from the midpoint of its top edge — `rgb(60, 52, 137)` for every icon here — then saving
without an alpha channel. Do not flatten onto white by reflex: if the baked radius were ever
*larger* than Apple's mask, white would show through at the corners.

### Widget — verify the bundle, then verify it on a real home screen

The widget is an **app extension**, and two things that are correct in the app are wrong in an
extension. Both shipped broken in v1.0, and neither was catchable by `xBillWidgetTests` — which
passed 7/7 throughout, because it links the framework directly into a test host and injects a
`UserDefaults`, exercising provider logic while touching neither bundle layout nor asset resolution.

Check the **archive**, not a Debug build:

```bash
A=$(find ~/Library/Developer/Xcode/Archives -name "*.xcarchive" -mtime -1 | head -1)
APP="$A/Products/Applications/xBill.app"
ls "$APP/Frameworks/"                                   # expect xBillWidgetCore.framework
ls "$APP/PlugIns/xBillWidget.appex/Assets.car"          # must exist
xcrun assetutil --info "$APP/PlugIns/xBillWidget.appex/Assets.car" \
  | grep -E "MoneyPositive|MoneyNegative"               # both must be present
```

- **No `Frameworks/` directory** → `WIDGET-01`. The extension dies in dyld on launch and iOS draws a
  **blank placeholder**, so it reads as "no data" rather than as a crash. `xBillWidgetCore` must be
  embedded by the **app** target — an extension resolves frameworks via the host app's `Frameworks/`.
- **No `Assets.car` in the `.appex`** → `WIDGET-02`. `Color("MoneyPositive")` resolves against
  `Bundle.main`, which for an extension is the `.appex`. An unresolvable colour renders **clear**, so
  the balance amount and icon are drawn invisible.

**Then add the widget to a real home screen and confirm it shows a figure.** This cannot be
delegated to a test. Note that "No data yet" in the widget *gallery* proves nothing — that is
`placeholder(in:)`, which WidgetKit renders without ever launching the extension.

### Third-party licences

Nothing in a build, a test, or App Store validation flags a missing attribution.

```bash
grep -rn "open.er-api.com" --include="*.swift" xBill/              # any call requires attribution
grep -rn "Rates By Exchange Rate API" --include="*.swift" xBill/   # must appear in the UI
```

- **ExchangeRate-API Open Access** permits commercial use **only with** a `Rates By Exchange Rate
  API` backlink. v1.0 shipped without it (`LIC-01`). It currently appears beside a live conversion
  in Add Expense **and** in the About screen; both must survive.
- Dependencies are MIT / Apache-2.0 and compel no in-app notice, but are credited in About.
- **SF Symbols are licensed for UI only** — not for an app icon, a logo, or marketing material.
- Keep third-party trademarks (Venmo, PayPal) out of the ASO **keyword** field; naming them as plain
  text for interoperability is fine.

### Privacy

- App Store Connect privacy labels match `APPSTORE_PRIVACY_RECONCILIATION.md`.
- Public privacy policy URL is `https://xbill.vijaygoyal.org/privacy`.
- Privacy policy covers Supabase, Resend, APNs/device tokens, selected contacts, avatar uploads, OCR-only receipts, exchange-rate API, local/widget cache, account deletion, and retained shared history.
- `xBill/PrivacyInfo.xcprivacy` and `xBillWidget/PrivacyInfo.xcprivacy` are included in built products.

### Review Notes

Include:

- Reviewer account email and rotated password.
- Backend is live.
- Seeded `Tokyo Trip` data is available.
- Receipt scanning is OCR-only and does not upload receipt images.
- Account deletion removes account/profile/avatar/device tokens while retaining shared expense history for other group members.
- Contact import uses Apple's contact picker and only selected contact emails are checked.

### Assets and Metadata

- Screenshots uploaded for required devices.
- Description, keywords, category, support URL, privacy policy URL, and copyright complete.
- No placeholder URLs such as `id0000000000`, `example.com`, `localhost`, or `127.0.0.1`.

Run:

```bash
rg -n "id0000000000|placeholder|example\\.com|localhost|127\\.0\\.0\\.1|TODO|FIXME" .
```

Review any findings before submission.

## 10. Known Non-Blocking Notes

- `SUPABASE_AUTH_EXTERNAL_APPLE_SECRET is unset` can appear from local Supabase CLI config. It is not a hosted-backend failure if Apple provider settings are configured in the Supabase dashboard.
- Older `GroupFlowUITests` notes mention iOS 26 simulator/XCTest tab-bar issues. The current preferred path is `scripts/run-coverage.sh full` or `scripts/run-coverage.sh regression-ui`; the latest full baseline passed on 2026-07-15 with `168` executed tests and `0` skips.
- Supabase free-tier pause prevention is not guaranteed by GitHub keep-alive traffic. Keep the project active before review.

## Archive verification — commands that must be read-only

Run these against the built archive. **Every command here reads; none writes.**

```bash
APP="<archive>/Products/Applications/xBill.app"

# Info.plist — use plistlib or `plutil -p`.
python3 -c "import plistlib,sys; d=plistlib.load(open(sys.argv[1],'rb')); \
  [print(f'{k:<32}', d.get(k,'*** MISSING ***')) for k in \
   ['CFBundleShortVersionString','CFBundleVersion','CFBundleDevelopmentRegion', \
    'ITSAppUsesNonExemptEncryption','UIDeviceFamily','CFBundleIdentifier']]" "$APP/Info.plist"

ls "$APP/Frameworks/xBillWidgetCore.framework"        # WIDGET-01
ls "$APP/PlugIns/xBillWidget.appex/Assets.car"        # WIDGET-02
ls "$APP/Metadata.appintents/nlu"                     # Siri, compiled
ls "<archive>/dSYMs"                                  # expect 3
find "<archive>" -iname "*ReceiptCorpus*" | wc -l     # expect 0
```

### ☠️ `plutil -extract KEY json FILE` OVERWRITES FILE
Without `-o -`, `plutil -extract` in any format other than `raw` writes the extracted value **back
over the source file**. Checking `UIDeviceFamily` this way on 2026-08-22 replaced a 2,199-byte
`Info.plist` with the 3 bytes `[1]`, and every check after it read a destroyed plist and reported
keys as missing. The archive was fine; the verification destroyed it, and had that gone unnoticed
an unusable build could have been uploaded. **Use `plutil -p`, or `plistlib`.**

### Siri: check `Metadata.appintents/nlu`, not `root.ssu.yaml`
`root.ssu.yaml` is the **intermediate** and appears in `Build/Products` but **not** in a successful
archive — the archive carries the compiled `nlu/nlu.lzfse` instead. Its absence is what a failed
"Archiving all locales" looks like, so assert on `nlu/` being present and non-empty. Asserting on
`root.ssu.yaml` reports a false failure on a good archive.

### "Executed 0 test" does not mean nothing ran
`xBillWidgetTests` and most of `xBillTests` are **Swift Testing**, whose cases are not counted by
XCTest's `Executed N tests` line. Read the `.xcresult` summary, or grep for `Test run with N tests`.

### A UI run killed mid-flight dirties the next one
`testArchiveUnarchiveRegression` failed once immediately after a `regression-ui` run was killed by
a timeout, then passed twice in isolation (7 passes, 1 failure overall). The suite creates and
archives real groups; interrupting it leaves that state half-applied. **Let the suite finish**, and
if you must kill it, treat the next run's failures as suspect until re-run in isolation.

### Never run two `xcodebuild` invocations against the same DerivedData

They share `Build/Intermediates.noindex/XCBuildData/build.db`. The second fails with
*"unable to attach DB ... database is locked"*, **cancels testing before building**, and reports
`0 tests` — which reads exactly like a suite that ran and found nothing. Hit on 2026-09-03 while
running the unit suite alongside a backgrounded UI run; the unit result bundle said
`total 0, passed 0, failed 0` for code that was in fact fine.

If you must overlap runs, give one its own `-derivedDataPath` (and expect a full clean build).
Otherwise sequence them. Either way, read the count from the **result bundle**, never from
`grep` over the output — see the entry below.

### ☠️ `strings | grep -c` cannot see a Swift literal of 15 bytes or fewer

Swift's **small-string optimization** stores any string literal whose UTF-8 length is ≤ 15 bytes
inline in the `String` struct — packed into instructions, never emitted to `__TEXT,__cstring`.
`strings` therefore reports **0** for it whether or not the code shipped, so a zero is not evidence
of absence.

Measured on the 1.6 archive (2026-09-03): `strings` extracted 26,801 entries and correctly found
`xBill.expenseDetail.editButton` (30 B), `Settle Up`, and `com.vijaygoyal.xbill` — while
`fork.knife` (10 B) returned **0** despite being live in `Expense.Category.systemImage` and
rendered on every expense row.

| Symbol | Bytes | `strings` verdict trustworthy? |
|---|---|---|
| `scrollContentHeight` | 19 | ✅ yes — a 0 means absent |
| `xbill-diagnostics` | 17 | ✅ yes |
| `AppDiagnostics` | 14 | ❌ no — use the 21-byte `xbill-diagnostics.log` instead |
| `ReceiptCorpus` | 13 | ❌ no — use `find "$APP" -iname '*ReceiptCorpus*'` instead |

**Before trusting any `strings | grep -c 0`, run a positive control**: grep a string you know is in
the build. If the control also returns 0, the check is inert. Prefer a filesystem check
(`find`), a long unique marker, or `nm`/`otool` over a short literal — and never add a short symbol
to this runbook's absence list.

Past claims re-checked against this: the "0 `scrollContentHeight`" and "0 corpus paths" lines in the
1.4/1.5 release notes are **sound** — the first is 19 bytes, the second was a `find`. No previous
release claim is invalidated.
