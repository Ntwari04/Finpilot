# Getting FinPilot onto your iPhone through TestFlight

The `ios-testflight` workflow in `codemagic.yaml` builds, signs and uploads the app. It needs the setup below once.
It has **not run yet**. Push reminders are not part of this build (step M7).

Never commit or paste the `.p8` key or any certificate. They go into Apple's and Codemagic's own pages only.

## 1. Apple Developer site (developer.apple.com, Certificates, Identifiers & Profiles)
1. **Identifiers:** add an App ID with the explicit bundle ID `rw.finpilot.finpilot`. Tick **Push Notifications** now,
   so the profile does not have to be remade for push later.

## 2. App Store Connect (appstoreconnect.apple.com)
1. **Apps, +, New App:** iOS, bundle ID `rw.finpilot.finpilot`, any SKU such as `finpilot`. The name must be unused
   on the App Store; if "FinPilot" is taken, pick another (the name under the icon stays FinPilot).
2. **Users and Access, Integrations, App Store Connect API:** generate a key with the **App Manager** role. Download
   the `.p8` file (Apple offers it once) and note the **Issuer ID** and **Key ID**.
3. **TestFlight, Internal Testing:** make a group, keep automatic distribution on, and add yourself.

## 3. Codemagic
The names of these screens differ a little between personal and team accounts.

1. **Developer Portal integration** (account settings, Integrations): add the key with the name **`finpilot-asc`**, the
   Issuer ID, the Key ID and the `.p8` file.
2. **Code signing identities, iOS certificates:** *Generate certificate*, type Apple Distribution, using `finpilot-asc`.
   Download the file it offers and keep it somewhere safe outside the repository; it is offered only once.
3. Back on the Apple site, **Profiles, +:** type **App Store Connect**, the App ID above, the certificate just made.
   Name it `FinPilot App Store`.
4. **Code signing identities, iOS provisioning profiles:** *Fetch profiles* and select that profile.
5. **The app's Environment variables:** add `SUPABASE_URL` and `SUPABASE_ANON_KEY` to a group named **`finpilot`**,
   with the values from your local `mobile/hosted.defines.json`. Use the publishable key only, never a secret or
   service-role key.

## 4. Build and install
1. Start **iOS TestFlight (signed, internal testers)** on `main`.
2. After the upload, Apple processes the build. In App Store Connect, TestFlight, answer the **export compliance**
   question for it. The app uses HTTPS and encrypts its offline queue with AES-256; answer it yourself, as it is a
   legal declaration.
3. Install **TestFlight** from the App Store on your iPhone, accept the invitation and install FinPilot.

## 5. First launch
This is the first time the app runs on iOS. It has no `GoogleService-Info.plist` yet, so push is expected to be
unavailable; if the app closes at start-up, that is the first thing to suspect. Then work through the checklist in
section 4 of `IOS_MIGRATION_PLAN.md`, apart from push.
