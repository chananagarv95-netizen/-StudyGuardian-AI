# StudyGuardian AI: biopsy report (2026-12-20)

Every file in `packages/shared`, `packages/parent_app`, `packages/child_app`
and `firebase/` was read, then the apps were **run end to end** on an Android 15
emulator against the local Firebase emulators (Auth, Firestore, Functions).

**Starting state:** the apps compiled, but the product did not work. The
Firestore rules didn't match the code, the child app never synced anything,
the Cloud Functions listened on paths that don't exist, and pairing could
never succeed. The parent app would always have been empty.

**State now:** the whole loop works on the emulator, from a parent
registering to the parent seeing the child's usage live and unpairing it.

Legend: **FIXED**: defect corrected and verified by running it.
**FIXED (code)**: corrected, but not exercised at runtime.
**WORKAROUND**: symptom handled, root cause stays.
**NOT VERIFIED**: could not be checked here.

---

## What was verified by running it

| Check | How | Result |
|---|---|---|
| Rules allow the real app flow, block attacks | `firebase/test/rules.test.mjs` (Firestore emulator) | 2/2 pass (1 flow, 21 attack cases). **Old rules fail the flow test** (control run). |
| Report generation | `firebase/functions/test/reports.test.js` | 2/2 pass |
| Shared utils | `flutter test` in packages/shared | 58/58 pass |
| Parent widgets/logic | `flutter test` in packages/parent_app | 3/3 pass |
| Static analysis | `flutter analyze` ×3 | 0 issues |
| Builds | debug + release APKs, both apps | all build; release APKs signed with per-app upload keys (`apksigner verify`). Release (R8-minified) builds were **not launched**: run once on a phone before shipping |
| End to end on emulator | parent register → pair → child join → sync → parent dashboard → sync mode → unpair → re-pair | **works**, details below |

End-to-end observations (all seen on screen or in Firestore):
1. Parent registers → profile written (`role: parent`) → router lands on Dashboard.
2. Pair Device → family + pairing code created atomically; reopening Pair reuses the family (1 family total).
3. Child: "Set up with family code" (anonymous sign-in) → Join Family → code typed in lowercase accepted → child added to family, device registered.
4. Usage Access GRANT opens the system screen; once granted the router goes to Home; foreground monitoring service starts (special-use FGS).
5. First sync writes `device_status`, `daily_usage`, `study_analytics`; parent dashboard updates live ("Online", "Updated just now", scores, summary).
6. Real usage numbers: Chrome used 75 s → 1 min, 2 opens, matching Android's own total (1:16).
7. Usage, App Details (real 7-day chart), Analytics "This Week" all render real data.
8. "New device paired" Cloud Function writes the in-app notification; bell shows a live badge.
9. Parent sets Live sync mode (rule allows only that field) → saved with 1 h expiry.
10. Parent unpairs → child detects it, stops its service and WorkManager job, returns to Join Family → re-pairing works.

---

## Bug ledger

### Firebase (rules, indexes, functions, config)
| # | Bug | Status |
|---|---|---|
| F1 | `firestore.rules` used other collection names (`deviceStatus`, `appUsage`, `studyAnalytics`) and fields (`familyName`, `inviteCode`, `isRead`…) than the code, so nearly every read/write was denied | FIXED: rewritten to match the code, with tests |
| F2 | A child could never join: it can't read a family before it is a member | FIXED: `pairing_codes/{code}` lookup (get only, never list) + rule letting a device add exactly itself to `childIds` |
| F3 | List queries relied on `get()` with the wildcard id (unprovable for queries) | FIXED: rules use `resource.data` |
| F4 | `firestore.indexes.json` indexed collections/fields that don't exist; real queries had no indexes | FIXED |
| F5 | No `firebase.json` / `.firebaserc`: nothing could be deployed or emulated | FIXED |
| F6 | All Cloud Function triggers watched non-existent paths (`families/{id}/usage` …), so they never fired | FIXED |
| F7 | Daily report wrote placeholder zeros, read a non-existent `devices` subcollection, no `familyId` | FIXED: aggregates real synced data; weekly (Mon) + monthly (1st) too |
| F8 | Push looked up `fcmToken`; users store `fcmTokens`. Dead tokens never pruned | FIXED (code) |
| F9 | Alerts would fire on every 15-min sync (spam) | FIXED: alert only when a threshold is crossed; per-sync "usage" push removed |
| F10 | Functions crashed in the Functions runtime: `admin.firestore.Timestamp` undefined | FIXED: modular `firebase-admin/*` imports (found on the emulator) |
| F11 | Node 18 runtime (decommissioned) | FIXED: Node 22, firebase-functions 6, firebase-admin 13 |
| F12 | Alerts only went to push; nothing wrote the in-app `notifications` list | FIXED |

### Shared package
| # | Bug | Status |
|---|---|---|
| S1 | `FirestoreService` parsed Firestore docs with `fromJson` (expects ISO strings, `id` in data), so any doc with a Timestamp threw a type error; ids came back empty | FIXED |
| S2 | No live streams; parent never saw pairing/syncs without a restart | FIXED: family, devices, user, daily usage/analytics streams |
| S3 | Family stream emitted locally-pending writes, so the parent's device/notification queries were denied right after creating a family | FIXED (race seen on the emulator) |
| S4 | No emulator switch for testing | FIXED: `--dart-define=USE_FIREBASE_EMULATOR=true` |
| S5 | No notification types for distraction / permission-revoked | FIXED |

### Child app
| # | Bug | Status |
|---|---|---|
| C1 | **Nothing ever synced**: `runFullSync`, the foreground service, WorkManager registration and the permission watchdog were never called | FIXED |
| C2 | `deviceId` never saved after registering, so everything downstream saw "not paired" | FIXED |
| C3 | Join screen treated the pairing code as a family id, so joining always failed | FIXED |
| C4 | Router: Join Family unreachable once signed in; Permissions "Continue" went to `/` (no such route); router rebuilt on every auth change | FIXED |
| C5 | Native channel lived in MainActivity, so it was unavailable in WorkManager's background engine | FIXED: local plugin `plugins/sg_native` |
| C6 | Background task only cleared the queue; pending queue silently discarded data | FIXED: real sync in background; fake queue removed |
| C7 | `queryUsageStats(INTERVAL_DAILY)` double-counted overlapping buckets; opens/longest session always 0 | FIXED: usage events |
| C8 | Parser ended a session when an app's *previous* screen stopped, so Chrome's 75 s counted as 0 | FIXED (found on the emulator) |
| C9 | StudyGuardian's own apps counted as "Education", inflating study score | FIXED (found on the emulator) |
| C10 | WorkManager initializer removed from the manifest without manual init (crash on first use) | FIXED |
| C11 | specialUse FGS type used on Android 10–13 where it doesn't exist | FIXED (code) |
| C12 | Boot receiver started monitoring on unpaired devices | FIXED (code) |
| C13 | Parent-set sync mode was never read | FIXED (code): each sync follows the parent's mode |
| C14 | Unpaired device kept syncing into permission errors | FIXED: returns to Join Family |
| C15 | Only Google sign-in (needs SHA-1 + OAuth setup) | FIXED: primary path is family code + anonymous sign-in; Google kept |
| C16 | QR shown by parent but no scanner on child | FIXED (code): scanner moved to child, CAMERA permission |
| C17 | Release APK unsigned (not installable), no proguard file | FIXED |

### Parent app
| # | Bug | Status |
|---|---|---|
| P1 | Every visit to Pair created a **new family**; predictable code generator | FIXED: reuse family, `Random.secure()` codes |
| P2 | Router rebuilt on every auth change (reset to splash) | FIXED |
| P3 | PIN lock never shown (AuthGate unreachable) | FIXED (code): lock at launch when a PIN is set |
| P4 | Biometrics always failed (`FlutterActivity` instead of `FlutterFragmentActivity`) | FIXED (code) |
| P5 | Register: profile write skipped when the router left the screen | FIXED: profile written (verified) |
| P6 | App Details "weekly trend" was **fabricated** (today × 0.8, 1.1, …) | FIXED: real last 7 days (verified) |
| P7 | Analytics Week/Month chips did nothing; entertainment hours shown as minutes | FIXED (Week verified) |
| P8 | Sync mode feature had no UI | FIXED: selector in Device Info (verified) |
| P9 | Device Info status showed the *selected* device, not the one opened | FIXED |
| P10 | Dashboard header always showed the first device; endless shimmer before first sync | FIXED |
| P11 | Stat cards overflowed by 12 px ("BOTTOM OVERFLOWED" stripes) | FIXED (found on the emulator) |
| P12 | Settings → Paired Devices opened Pair (creating a family) | FIXED → device list |
| P13 | Report top-apps minutes read the wrong field (always 0); raw DateTime strings | FIXED (code) |
| P14 | FCM never initialised, token never saved | FIXED: token saved (verified); push delivery NOT VERIFIED |
| P15 | Login error mapping missed `invalid-credential`; no forgot-password | FIXED (code) |
| P16 | Default `widget_test.dart` referenced a non-existent `MyApp` (suite didn't compile) | FIXED: 3 real tests |
| P17 | Release APK unsigned, missing proguard file | FIXED |
| P18 | Debug builds couldn't reach the emulators (cleartext blocked) | FIXED: debug-only network security config |

### Round 2: independent review (Codex, read-only) on 2026-12-21
A second model reviewed the PR. Its findings were checked against the code; the real ones are fixed and covered by tests (rules test now 3 cases, functions test 3 cases; the new rules test **fails against the round-1 rules**, a control run).

| # | Finding | Status |
|---|---|---|
| R1 | Knowing a family id was enough to join it (no proof of the code) | FIXED: join must write `pairing_codes/{code}/joins/{uid}` in the same batch |
| R2 | A child could read siblings' devices, usage, status and reports | FIXED: monitoring data readable by parents and the owning child only |
| R3 | Unpair deleted the device but left the child in the family; history became unreadable; a child could delete its own device | FIXED: unpair marks `unpaired` and removes the child from `childIds`; only parents delete |
| R4 | A (future) second parent could remove the primary | FIXED: only the primary parent administers the family |
| R5 | Push alerts kept reaching a phone after the parent signed out; duplicate refresh listeners | FIXED (code): token removed + listener cancelled on sign-out |
| R6 | A day was never completed if the child synced it after midnight | FIXED (code): first sync of a day also finishes the days since the last sync (≤ 7); the report job refreshes the previous day |
| R7 | An app already open when the counting window starts counted as 0 | FIXED (code, by Codex; reviewed): 12 h lookback + day-rollover event, time clipped to the window |
| R8 | A child could override the parent's sync mode | FIXED |
| R9 | A child could read, forge or clear parent alerts | FIXED: alerts are parent-only; a child may post only its own permission-revoked alert |
| R10 | Report days follow `REPORT_TIMEZONE` (Asia/Kolkata), devices use local time | Known limit (see below) |
| R11 | Retried triggers could duplicate alerts and pushes | FIXED: event-derived ids + `create()` |
| R12 | Two instances of the same screen open at once can cut a session | Known limit: Android exposes no public instance id |
| R13 | `getFamilyByPairingCode` would be denied by the rules | FIXED: unused method removed |

Also in round 2: release builds now sign with per-app **upload keys** (outside the repo); the family is named after the parent's profile name.

---

## Not verified / known limits
- **Push delivery** (FCM → phone): functions run and tokens are saved, but sending needs the deployed functions with real credentials.
- **Scheduled reports in production**: builder tested on seeded data; the cron trigger itself is not run locally. Report day boundaries use `REPORT_TIMEZONE = "Asia/Kolkata"`.
- **Live mode** can only sync every few minutes while the child app is open; Android's WorkManager minimum in the background is 15 min.
- **Google sign-in, biometrics, QR scanning**: need a real device and SHA-1/OAuth setup; not exercised.
- **Unused code left in place**: the 6 parent repository classes in `parent_app/lib/data/repositories/`, the parent-role system (no UI to invite a second parent), and `CategoryBreakdownScreen` (route exists, no link).
- Report days use `REPORT_TIMEZONE = "Asia/Kolkata"`; families in other time zones get reports cut on India's calendar day.
- Two windows of the same activity open at once can cut a usage session short (no public instance id on Android).

## What you need to do in the Firebase console
1. **Register the child app** (`com.studyguardian.child` and `com.studyguardian.child.debug`) in project `studyguardian-ai-e52e5` and replace `packages/child_app/android/app/google-services.json`. The current file is a placeholder.
2. Enable **Anonymous** and **Email/Password** sign-in (Authentication → Sign-in method).
3. Deploy: `firebase deploy --only firestore:rules,firestore:indexes,functions` (the Blaze plan is required for functions).
4. **Back up `~/.studyguardian-keys/`** (upload keystores + passwords). Losing it means you cannot publish updates to apps signed with it.

## How to re-run the checks
```bash
# Java 21 (Android Studio's JBR); firebase-tools 15 needs Java 25, so pin 14
export JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home"
npx firebase-tools@14 emulators:exec --only firestore \
  "npm --prefix firebase/test test && npm --prefix firebase/functions test"
(cd packages/shared && flutter test); (cd packages/parent_app && flutter test)
# Apps against local emulators:
npx firebase-tools@14 emulators:start --only auth,firestore,functions
flutter run --dart-define=USE_FIREBASE_EMULATOR=true   # in each app folder
```
