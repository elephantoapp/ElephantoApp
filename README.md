# Elephanto v1.115.0-beta.1 (archived notes)

> **Historical pre-release notes only.** Originally published 2026-10-09 (US Central). This public archive contains these notes only, not the original app source or installer.

## ✨ New Features

- Allow deletion-only Live sync on low-space volumes and check actual copy bytes plus reserve for small transfers.

## 🔧 Improvements & Stability

- Show Dashboard cache cleanup completion on its own with one border and Back to Dashboard. Group Cache Review folders by app and improve communication/developer helper categorization.
- Preserve unsaved plan edits during navigation. Offer Save Changes, Discard Changes, and Cancel when switching saved plans; failed saves keep the draft open.
- Keep selected Appearance and Interaction sound values fully visible.

## 🐞 Bug Fixes

- Stop stale transfers when destination identity changes; reconcile Live mirrors after idle source/destination replacement and periodically catch missed filesystem events.
- Reject disappeared or replaced chosen Restore output folders, and keep preview instructions fully readable.

[Download the latest stable release](https://github.com/elephantoapp/ElephantoApp/releases/latest) · [Full release history](https://www.elephantoapp.com/release-notes)
