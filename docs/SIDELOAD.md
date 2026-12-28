# FinPilot on an iPhone without a paid Apple account

The `ios-sideload-ipa` workflow builds an unsigned app file. A sideloading tool on Windows signs it with a free Apple
ID and installs it. **This route has not been tried with FinPilot yet.**

## Limits
- The app stops opening after **7 days**; install it again. Install over the old one rather than deleting it.
- **No push notifications.** Reminders still appear inside the app.
- A free Apple ID allows only a few sideloaded apps at a time.
- Entries you saved offline and have not sent exist only on the phone: open the app online before it expires.

## Safety
Sideloadly and AltStore are third-party tools, not Apple's, and they ask for an Apple ID and password. Download only
from the official site, and consider a separate Apple ID used for nothing else. Never put that password in a file or
in chat.

## Steps
1. In Codemagic, add the app's environment variables `SUPABASE_URL` and `SUPABASE_ANON_KEY` in a group named
   **`finpilot`**, with the values from your local `mobile/hosted.defines.json`. Publishable key only.
2. Start **iOS unsigned IPA (sideload with a free Apple ID)** on `main`, then download `FinPilot-unsigned.ipa`.
3. On Windows, install [Sideloadly](https://sideloadly.io) and follow its page for what else it needs (Apple's iTunes
   and iCloud).
4. Connect the iPhone by cable, tap **Trust**, open the IPA in Sideloadly, sign in there and start.
5. On the iPhone, turn on **Developer Mode** (Settings, Privacy and Security) and, if asked, trust your Apple ID under
   Settings, General, VPN and Device Management. Then open FinPilot.

## First launch
This is the first time the app runs on iOS. There is no `GoogleService-Info.plist`, so push is expected to be
unavailable; if the app closes at start-up, suspect that first. Check that sign-in works, that swiping from the left
edge goes back, and that tapping outside closes the number keypad.
