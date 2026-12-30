# Signed Android releases

## Create the key, once
Run in your own PowerShell, from the repository root:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\create-upload-key.ps1
```

It asks for a password and writes `finpilot-upload.jks` in your user folder and `mobile/android/key.properties`
(git-ignored; it holds the password in plain text, which is how Android builds read it). **Back up the `.jks` file and
the password off this computer.** Never commit either.

## Build
From `mobile/`:

```powershell
flutter build appbundle --release --dart-define-from-file=hosted.defines.json
```

`flutter build apk` is signed with the same key. Without `key.properties` the build still works but warns that it used
the debug key, which Google Play refuses.

## Switching a phone from the old debug-signed app
Android will not install over an app signed with another key. Open FinPilot online first so that unsent entries are
sent, uninstall it, then install the new build and sign in. Data on the server is not affected.

## Google Play, when you publish
Use Play App Signing: Google keeps the app signing key and this key is only the upload key, which can be reset if lost.
