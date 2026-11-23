# Elephanto v1.146.1 (archived notes)

> **Historical release notes only.** Originally published 2026-11-23 (US Central). This public archive contains these notes only, not the original app source or installer.

## 🔧 Improvements & Stability

- Keep Plan and Storage Explorer headings aligned when switching views.
- Keep Live transfer indicators tied to current backup activity without waiting on invalid transfer-state files.
- Improve recovery guidance for archives that could not be verified.

## 🐞 Bug Fixes

- Prevent Cache Review from cleaning contents that become protected after selection.
- Preserve older archives when verification fails and refresh recovery actions after the problem is repaired.
- Refresh Notifications unread counts when switching plan context and prevent row swipes from starting beneath the pinned heading.
- Show offline and access-recovery guidance for the correct Primary or Secondary destination, with one recovery action per affected location.
- Keep Retry available after a failed plan reload without applying unsaved changes to a different plan.
- Correct AI Models storage maps when models or stores share files.

## ⚠️ Known Issues

- Some Cache Review folder paths may still show an arrow cursor on hover. Right-click actions remain available.
- The Notifications panel may show a delayed unread count after a notification is dismissed.

[Download the latest stable release](https://github.com/elephantoapp/ElephantoApp/releases/latest) · [Full release history](https://www.elephantoapp.com/release-notes)
