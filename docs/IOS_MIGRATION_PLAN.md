# FinPilot on iOS: audit, compatibility assessment and migration plan

Date: 2026-12-28. Code audited: `main` at `173746d`.

**Progress (M1 to M5 approved and done on Windows, 2026-12-28).** The iOS behaviour fixes, the `ios/` project, the app icon, `codemagic.yaml` and iPhone layout tests are in. **The unsigned iOS compile check passed on Codemagic** (commit `6161726`, reported by the owner), after analysis was told to skip build output. **Nothing has run on an iPhone or simulator yet.** The `ios-testflight` workflow (M6) is written but has not run; its account setup is in `TESTFLIGHT.md`. The layout tests also found and led to fixes for dropdowns overflowing with long account names and buttons under the home indicator. Sections 1 and 2 describe the code as audited, before these changes. Still open: M6 to M10.

## 1. Audit

### 1.1 What the app is
- Flutter 3.44.4 app in `mobile/` (feature-first, Riverpod, GoRouter). **Android only: there is no `ios/` folder.**
- Backend: Supabase (PostgreSQL, Auth, two Edge Functions `send-push` and `review-model`), 24 migrations. RLS is enabled on all 27 tables.
- Features in the app: auth, onboarding, accounts, transactions and transfers, reversals, zero-based budgeting, bills and recurring income, savings goals, debts, reports, reconciliation, CSV import, reminders, push, AI category suggestions and weekly review, offline entry queue, account deletion.

### 1.2 Where the brief differs from the code
| Expected | Actual |
|---|---|
| SQLite local persistence | **No SQLite.** The only local data is an offline queue: one AES-256-GCM encrypted file, key in the platform keystore. There is no offline read cache. |
| Investment monitoring | **Not built.** "Investment" is only an account type. |
| Offline transaction entry | New entries and transfers only. |
| Conflict resolution | Every queued write carries an operation id, so a retry cannot post twice. The server is the only ledger; phones never merge balances. |
| Transaction detection | Database and review screen exist; nothing on the phone captures messages. iOS does not allow reading SMS, so any future SMS capture is Android only. |

This plan keeps the existing design: it does not add SQLite or investment monitoring. Either would be a separate feature.

### 1.3 Financial integrity
- Money is a Dart `int` of whole francs and `bigint` in the database. `double` appears only to draw charts and progress bars.
- Balances are calculated in the database, so Android and iOS cannot disagree.
- The app holds only the publishable key and refuses to start with a service-role or secret key.
- None of this needs to change for iOS.

### 1.4 Baseline (run 2026-12-28 on Windows)
| Check | Result |
|---|---|
| Format and `flutter analyze --fatal-infos` | clean |
| Unit and widget tests | 542 passed, 1 skipped |
| Integration tests against local Supabase | 144 passed |
| pgTAP database tests, clean database | 1,487 passed |
| Edge Function tests | 17 passed |
| Android App Bundle (release) | builds, 55.7 MB |
| GitHub Actions `mobile` on `173746d` | passed |

Not run: the concurrency, load and backup drills (CI runs them when `supabase/` changes), and any test on a physical phone.

Two notes. On the everyday local database, which holds test data, two pgTAP files fail; on a clean one all pass. `scripts/run-db-tests.sh` (the no-CLI runner) was repaired afterwards and passes all 1,487.

### 1.5 Android release gaps found
- Release builds are **signed with the debug key**. Google Play will not accept them.
- The launcher icon is a single small PNG, apparently the Flutter default.
- `applicationId` still carries the template TODO comment.
- There is no Play Console configuration in the repository to preserve.

## 2. Compatibility assessment

### 2.1 Plugins
All native plugins publish iOS implementations. Minimum iOS declared by each:

| Plugin | Minimum iOS |
|---|---|
| firebase_core, firebase_messaging | **15.0** |
| file_picker | 14.0 |
| app_links, connectivity_plus, flutter_secure_storage, shared_preferences, url_launcher | 13.0 or lower |
| path_provider | not declared |

So the app's deployment target must be **iOS 15.0** (the Flutter template says 13.0).

### 2.2 Problems that would show on an iPhone
| # | Problem | Severity | Fix |
|---|---|---|---|
| C1 | **Swipe-back is lost.** The redesign's custom page transition is also applied to iOS, which removes the back gesture. | High | Use the Cupertino transition on iOS, keeping the green background. |
| C2 | **Sign-in survives uninstall.** iOS keeps Keychain items after the app is deleted, so a reinstall would be signed in again. | High | On first run after install, clear FinPilot's Keychain items. |
| C3 | Keychain and backup defaults are looser than Android's (`allowBackup=false`). | Medium | Keychain "this device only"; exclude the offline queue from iCloud backup. |
| C4 | Push: iOS hands out the FCM token only after Apple's APNs token arrives, so the first registration can silently do nothing. Without `GoogleService-Info.plist`, start-up behaviour is untested. | Medium | Wait for the APNs token; handle foreground display; test both. |
| C5 | The iOS number keypad has no Done key, and the app never dismisses the keyboard on tap outside. Forms could hide their Save button. | Medium | Dismiss on tap outside and on drag. |
| C6 | Layout has never been seen with a notch, Dynamic Island or home indicator. | Unknown | Widget tests at iPhone sizes and insets, then a real device. |
| C7 | No iOS icon or launch screen. | Required | FinPilot icon (both platforms) and a `#050706` launch screen. |

No change needed for: amount entry with a minus sign (only reconciliation allows it, and it asks for a signed keypad), network security (the hosted project is HTTPS), permissions (the document picker needs no usage description), deep links (the app has none).

Password reset by email does not work on either platform today (no real site URL). It is unchanged by this plan.

### 2.3 Building without a Mac
| Need | How |
|---|---|
| Create `ios/` | `flutter create --platforms=ios` on Windows, then hand-edit settings. Only a Codemagic build proves them. |
| Compile and sign | Codemagic macOS. Apple requires Xcode 26 or later for uploads; reports say the iOS 27 SDK from April 2027 (not confirmed on Apple's page). |
| Secrets | `google-services.json`, `GoogleService-Info.plist` and `hosted.defines.json` are git-ignored, so Codemagic gets them as encrypted variables. |
| Cost | Codemagic personal plan: 500 free macOS M2 minutes a month. Apple Developer Program: USD 99 a year. |
| Test on your iPhone | TestFlight. Needs the paid Apple membership. |
| iOS integration tests | The existing ones need a local Supabase, which needs Docker and is unlikely to run on Codemagic's Macs. Simulator tests would use in-memory fakes. |

The GitHub repository is **public**. No key or credential file is tracked. The docs do name the Supabase project reference and Firebase project id; these are not secrets, but they are visible.

## 3. Migration plan

Nothing below starts until you approve it. Each step is its own commit, with tests, and keeps the Android checks green.

| Step | Work | Files | Done when | Needs from you |
|---|---|---|---|---|
| M1 | iOS behaviour fixes C1, C2, C3, C5 | `theme.dart`, `ambient_background.dart`, `main.dart`, secure storage classes, tests | Tests cover each; Android unchanged on the emulator | nothing |
| M2 | Add `ios/`: bundle id `rw.finpilot.finpilot`, iOS 15, name, portrait and iPhone only, launch screen | `mobile/ios/**` | Files in place | confirm bundle id |
| M3 | FinPilot app icon for both platforms | icon assets | Shown on emulator | approve the icon |
| M4 | `codemagic.yaml`: analyze, test, unsigned iOS build | `codemagic.yaml` | **First green iOS compile** | connect Codemagic to GitHub |
| M5 | iPhone layout tests (sizes, safe areas, large text) | `test/**` | Pass | nothing |
| M6 | Signing and TestFlight workflow | `codemagic.yaml` | Build appears in TestFlight | Apple membership; App Store Connect API key entered in Codemagic |
| M7 | Push on iOS (C4) | push service, entitlements, `docs/PUSH.md` | A reminder reaches your iPhone | APNs key; iOS app in Firebase |
| M8 | Android release signing and AAB workflow | `build.gradle.kts`, `codemagic.yaml` | Signed AAB | create and back up a keystore |
| M9 | Device testing on your iPhone and Android, fixes, final report | | Checklist in section 4 passes | about an hour of your testing |
| M10 | App Store and Play listings (only if you want public release) | store material | Submitted | privacy policy page, screenshots, review demo account |

M1 to M5 need no Apple account. Start Apple enrolment now, since approval takes time.

**M8 status:** release signing is in the Gradle file and the key script is written ([ANDROID_RELEASE.md](ANDROID_RELEASE.md)). The owner still has to create the key; no Codemagic AAB workflow has been added.

**M8 warning:** a new signing key means the current debug-signed Android install must be removed before the new one installs. Data on the server is unaffected; send any queued offline entries first.

**Dependencies:** M5 and M9 need none. Running simulator tests in Codemagic would add Flutter's `integration_test` dev dependency; I would ask before adding it.

## 4. Device acceptance checklist (M9)
Sign in, sign out, reinstall; each tab and screen; swipe back; add, transfer and reverse; add offline, reconnect, confirm it posts once; budgets, bills, goals, debts, reports; CSV import from Files; reconcile with a negative balance; push during and outside quiet hours; account deletion and cancel; same totals on iPhone and Android for the same account.

## 5. Risks
- The first iOS builds usually fail on signing or plugin settings; each attempt spends free minutes.
- Until M6 nobody has run FinPilot on iOS. A green build is not device compatibility.
- App Store review of a finance app from an individual account may raise questions (unverified). TestFlight for your own use avoids public review.

## 6. Sources
- [Apple: upcoming requirements](https://developer.apple.com/news/upcoming-requirements/?id=04282026a)
- [Apple: programme enrolment](https://developer.apple.com/support/enrollment/)
- [Codemagic pricing](https://docs.codemagic.io/billing/pricing/)
- [Codemagic iOS signing](https://docs.codemagic.io/yaml-code-signing/signing-ios/)
- [Codemagic App Store Connect publishing](https://docs.codemagic.io/yaml-publishing/app-store-connect/)
- [Flutter: Swift Package Manager](https://docs.flutter.dev/packages-and-plugins/swift-package-manager/for-app-developers)
