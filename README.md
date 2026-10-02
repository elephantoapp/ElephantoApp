# Elephanto v1.104.0-beta.1 (archived notes)

> **Historical pre-release notes only.** Originally published 2026-10-01 (US Central). This public archive contains these notes only, not the original app source or installer.

## ✨ New Features

- Allow individual Review Only selection when the entire folder can be checked. Confirm the selection and size before cleanup, revalidate contents, remove links without following them, and keep protected or unreadable folders unavailable for deletion.

## 🔧 Improvements & Stability

- Open Cache Review in a separate popup, with one combined tip and consistent readable text. Separate optional Review Only folders from normal categories, minimize their list and filter between Review and Delete or Review Protected; Select All never selects them.
- Show measured cache storage separately from space available to clean, including communication caches and excluded folders. Preserve partial measurements without presenting them as a complete scan.
- Check source and both destination permissions in the foreground app before manual backup or Retry. Keep a healthy destination available when the other is denied, and show actionable permission, missing-folder, disconnected-drive, storage and transfer failures.
- Improve responsiveness during background-service startup checks and service recovery after app replacement. Simplify restore-point rows by removing the redundant Browse control.
- Verify archive keys persist before confirming Unlock on This Mac. Show a success confirmation and updated Preferences status; keep credential and Keychain errors visible, with verification running off the main thread.

[Download the latest stable release](https://github.com/elephantoapp/ElephantoApp/releases/latest) · [Full release history](https://www.elephantoapp.com/release-notes)
